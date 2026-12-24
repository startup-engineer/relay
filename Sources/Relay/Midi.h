#pragma once
#include "Scheduler.h"
#include <array>

struct MidiEndpoint {
    const uint64_t id;
    std::atomic<unsigned> on{0}, off{0}, failures{0};
    // Accessed only by the renderer.
    unsigned channels = 0;
    uint64_t pedals[16][2]{};
    explicit MidiEndpoint(uint64_t token) : id(token) {}
};

// One router per host. Producers only see the numeric destination at receipt.
// The audio thread resolves it against the current graph and owns all releases.
class MidiRouter : public Scheduler {
    struct Note {
        uint64_t target;
        uint32_t source;
        unsigned channel, key;
    };
    static constexpr unsigned limit = 512;
    std::array<Note,limit> notes{};
    unsigned count = 0;
    uint64_t down[16][2]{};

    // The low six bits identify a pedal slot. Reuse changes the generation,
    // so even a delayed CoreMIDI callback cannot target the new connection.
    std::atomic<uint32_t> generation[64]{};
    std::atomic<uint64_t> retired{0};

    template<class Endpoint, class Emit>
    void releaseSources(uint64_t mask, unsigned tracks, Endpoint endpoint, Emit emit) {
        unsigned keep = 0;
        for (unsigned j=0; j<count; ++j) {
            const auto note = notes[j];
            if (!(mask & (uint64_t(1) << note.source))) {
                notes[keep++] = note;
                continue;
            }
            for (unsigned i=0; i<tracks; ++i) {
                if (endpoint(i).id != note.target) continue;
                if (emit(i,128+note.channel,note.key,0)) ++endpoint(i).off;
                break;
            }
        }
        count = keep;
        for (unsigned c=0; c<16; ++c) {
            for (unsigned p=0; p<2; ++p) {
                if (!(down[c][p] & mask)) continue;
                down[c][p] &= ~mask;
                for (unsigned i=0; i<tracks; ++i) {
                    auto &owners = endpoint(i).pedals[c][p];
                    if (!(owners & mask)) continue;
                    owners &= ~mask;
                    if (!owners) emit(i,176+c,p ? 66 : 64,0);
                }
            }
        }
    }

public:
    std::atomic<uint64_t> selected{0};
    std::atomic<unsigned> unmatched{0}, held{0}, resets{0};
    uint32_t sourceToken(unsigned slot) const {
        return generation[slot].load() | slot;
    }
    void disconnect(unsigned slot) {
        generation[slot].fetch_add(64);
        retired.fetch_or(uint64_t(1) << slot);
    }
    void receive(uint32_t word, uint64_t time, uint32_t token) {
        if (sourceToken(token & 63) == token) push(word,time,token,selected.load());
    }

    // Called with audio stopped when installing a different project.
    void clear() {
        discard();
        count = 0;
        held = 0;
        for (auto &row : down) row[0] = row[1] = 0;
        panic = false;
    }

    // endpoint(i) and send(i,...) both use the same immutable block view.
    template<class Endpoint, class Send>
    void render(MidiBlock block, unsigned tracks, Endpoint endpoint, Send send) {
        auto find = [&](uint64_t id) {
            for (unsigned i=0; i<tracks; ++i)
                if (endpoint(i).id == id) return i;
            return tracks;
        };
        unsigned frame = 0;
        auto emit = [&](unsigned i,unsigned status,unsigned key,unsigned value) {
            auto &port = endpoint(i);
            port.channels |= 1u << (status & 15);
            if (send(i,status,key,value,frame)) {
                ++port.failures;
                panic = true;
                return false;
            }
            return true;
        };
        if (panic.exchange(false)) {
            discard();
            ++resets;
            for (unsigned j=0; j<count; ++j) {
                auto owner = find(notes[j].target);
                if (owner < tracks) emit(owner,128+notes[j].channel,notes[j].key,0);
            }
            count = 0;
            held = 0;
            for (auto &row : down) row[0] = row[1] = 0;
            for (unsigned i=0; i<tracks; ++i) {
                auto &port = endpoint(i);
                for (unsigned c=0; c<16; ++c) {
                    if (!(port.channels & (1u<<c))) continue;
                    port.pedals[c][0] = port.pedals[c][1] = 0;
                    for (unsigned cc : {64u,66u,123u,120u}) emit(i,176+c,cc,0);
                }
            }
            return;
        }
        // Snapshot the event queue before claiming retirements. Any events
        // for a reused slot in this batch must follow its old releases.
        dispatch(block,[&]{
            if (retired.load()) releaseSources(retired.exchange(0),tracks,endpoint,emit);
        },[&](MidiEvent e,unsigned offset) {
            const unsigned slot = e.source & 63;
            if (sourceToken(slot) != e.source) return;
            frame = offset;
            unsigned status = (e.word >> 16) & 255, channel = status & 15;
            unsigned kind = status >> 4, key = (e.word >> 8) & 127, v = e.word & 127;
            unsigned target = find(e.target);
            auto bit = uint64_t(1) << slot;
            if (kind == 8 || (kind == 9 && !v)) {
                // FIFO pairs overlapping presses without manufacturing a retrigger.
                for (unsigned j=0; j<count; ++j) {
                    const auto note = notes[j];
                    if (note.channel != channel || note.key != key || note.source != slot) continue;
                    std::move(notes.begin()+j+1,notes.begin()+count,notes.begin()+j);
                    --count;
                    unsigned owner = find(note.target);
                    if (owner < tracks && emit(owner,128+channel,key,v)) ++endpoint(owner).off;
                    return;
                }
                ++unmatched;
                return;
            }
            if (kind == 11 && (key == 64 || key == 66)) {
                unsigned p = key == 66;
                auto &mask = down[channel][p];
                if (v >= 64) mask |= bit;
                else mask &= ~bit;
                for (unsigned i=0; i<tracks; ++i) {
                    auto &owners = endpoint(i).pedals[channel][p];
                    bool applies = i == target || (owners & bit);
                    for (unsigned j=0; !applies && j<count; ++j)
                        applies = notes[j].source == slot && notes[j].channel == channel &&
                                  notes[j].target == endpoint(i).id;
                    if (!applies) continue;
                    if (v >= 64) owners |= bit;
                    else owners &= ~bit;
                    if (v >= 64 || !owners) emit(i,status,key,v);
                }
                return;
            }
            if (kind == 9) {
                if (count == limit) { ++drops; panic = true; return; }
                // Keep a placeholder even when no track is armed, so its release
                // cannot terminate a later press of the same key on another track.
                notes[count++] = {e.target,slot,channel,key};
                if (target == tracks) return;
                auto &port = endpoint(target);
                auto &sustain = port.pedals[channel][0];
                if ((down[channel][0] & bit) && !(sustain & bit)) {
                    sustain |= bit;
                    emit(target,176+channel,64,127);
                }
                if (emit(target,status,key,v)) ++port.on;
                return;
            }
            if (kind == 11 && (key == 120 || key == 123 || key == 121)) {
                if (key == 121) down[channel][0] = down[channel][1] = 0;
                else {
                    auto end = std::remove_if(notes.begin(),notes.begin()+count,
                        [&](const Note &n){return n.channel == channel;});
                    count = unsigned(end - notes.begin());
                }
                for (unsigned i=0; i<tracks; ++i) {
                    auto &port = endpoint(i);
                    if (!(port.channels & (1u<<channel)) && target != i) continue;
                    if (key == 121) port.pedals[channel][0] = port.pedals[channel][1] = 0;
                    emit(i,status,key,v);
                }
                return;
            }
            if (target < tracks) emit(target,status,key,v);
        });
        held = count;
    }
};
