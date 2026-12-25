#pragma once
#include "Scheduler.h"
#include <array>

struct MidiEndpoint {
    const uint64_t id;
    std::atomic<unsigned> on{0}, off{0}, failures{0};
    // Accessed only by the renderer.
    unsigned channels = 0;
    uint64_t lastGroup = 0;
    bool inGroup = false;
    uint64_t pedals[16][2]{};
    explicit MidiEndpoint(uint64_t token) : id(token) {}
};

// The scheduler stores a single 64-bit destination at receipt. A direct port
// ID occupies the low 63 bits. A group stores 32 membership bits and a serial.
// Slots stay with their live ports even after disarming or reordering. Reuse
// stamps the replacement so queued events and held releases skip it.
class MidiArms {
    static constexpr uint64_t group = uint64_t(1) << 63;
    struct Slot {
        std::atomic<uint64_t> id{0};
        std::atomic<uint64_t> birth{0};
    };
    Slot slots[32];
    uint64_t serial = group; // single control writer
public:
    std::atomic<uint64_t> armed{0};
    void setArmed(const uint64_t *ids,unsigned size,const uint64_t *live,unsigned tracks) noexcept {
        if (size <= 1) {
            armed = size ? ids[0] : 0;
            return;
        }
        uint64_t mask = 0;
        for (unsigned j=0; j<size; ++j) {
            unsigned free = 32;
            for (unsigned i=0; i<32; ++i) {
                const auto id = slots[i].id.load();
                if (id == ids[j]) { free=i; break; }
                if (free == 32 && (!id || std::find(live,live+tracks,id) == live+tracks)) free=i;
            }
            // ids is a subset of at most 32 live ports.
            if (free == 32) return;
            auto &slot = slots[free];
            if (slot.id != ids[j]) {
                serial += uint64_t(1) << 32;
                slot.birth = serial;
                slot.id = ids[j];
            }
            mask |= uint64_t(1) << free;
        }
        armed = serial | mask;
    }
    bool matches(uint64_t target,MidiEndpoint &port) const noexcept {
        if (!(target & group)) return target == port.id;
        // A group token has immutable membership for this endpoint's
        // lifetime. Repeated events need no slot lookups or graph rebuild.
        if (port.lastGroup == target) return port.inGroup;
        port.lastGroup = target;
        port.inGroup = false;
        for (uint32_t bits=uint32_t(target); bits; bits &= bits-1) {
            const auto &slot = slots[__builtin_ctz(bits)];
            if (slot.id != port.id) continue;
            port.inGroup = slot.birth <= target;
            break;
        }
        return port.inGroup;
    }
    template<class Endpoint, class Visit>
    void visit(uint64_t target,unsigned tracks,Endpoint endpoint,Visit fn) const {
        for (unsigned i=0; i<tracks; ++i) {
            if (!matches(target,endpoint(i))) continue;
            fn(i);
            if (!(target & group)) break;
        }
    }
};

struct IgnoreMidiInput {
    void event(unsigned,unsigned,unsigned,unsigned,unsigned) const {}
    void disconnect(unsigned) const {}
    void panic() const {}
};

// One router per host. Producers only see the numeric destination at receipt.
// The audio thread resolves it against the current graph and owns all releases.
class MidiRouter : public Scheduler, private MidiArms {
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
            visit(note.target,tracks,endpoint,[&](unsigned i){
                if (emit(i,128+note.channel,note.key,0)) ++endpoint(i).off;
            });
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
    using MidiArms::setArmed;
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
        if (sourceToken(token & 63) != token) return;
        const auto target = armed.load();
        push(word,time,token,target ? target : selected.load());
    }

    // Called with audio stopped when installing a different project.
    void clear() {
        armed = 0;
        discard();
        count = 0;
        held = 0;
        for (auto &row : down) row[0] = row[1] = 0;
        panic = false;
    }

    // endpoint(i) and send(i,...) both use the same immutable block view.
    template<class Endpoint, class Send, class Capture=IgnoreMidiInput>
    void render(MidiBlock block, unsigned tracks, Endpoint endpoint, Send send, Capture &&capture={}) {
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
            capture.panic();
            discard();
            ++resets;
            for (unsigned j=0; j<count; ++j) {
                visit(notes[j].target,tracks,endpoint,[&](unsigned i){
                    emit(i,128+notes[j].channel,notes[j].key,0);
                });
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
            if (!retired.load()) return;
            auto mask = retired.exchange(0);
            releaseSources(mask,tracks,endpoint,emit);
            for (; mask; mask &= mask-1) capture.disconnect(__builtin_ctzll(mask));
        },[&](MidiEvent e,unsigned offset) {
            const unsigned slot = e.source & 63;
            if (sourceToken(slot) != e.source) return;
            frame = offset;
            unsigned status = (e.word >> 16) & 255, channel = status & 15;
            unsigned kind = status >> 4, key = (e.word >> 8) & 127, v = e.word & 127;
            capture.event(slot,status,key,v,offset);
            auto bit = uint64_t(1) << slot;
            if (kind == 8 || (kind == 9 && !v)) {
                // FIFO pairs overlapping presses without manufacturing a retrigger.
                for (unsigned j=0; j<count; ++j) {
                    const auto note = notes[j];
                    if (note.channel != channel || note.key != key || note.source != slot) continue;
                    std::move(notes.begin()+j+1,notes.begin()+count,notes.begin()+j);
                    --count;
                    visit(note.target,tracks,endpoint,[&](unsigned i){
                        if (emit(i,128+channel,key,v)) ++endpoint(i).off;
                    });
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
                    bool applies = matches(e.target,endpoint(i)) || (owners & bit);
                    for (unsigned j=0; !applies && j<count; ++j)
                        applies = notes[j].source == slot && notes[j].channel == channel &&
                                  matches(notes[j].target,endpoint(i));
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
                visit(e.target,tracks,endpoint,[&](unsigned i){
                    auto &port = endpoint(i);
                    auto &sustain = port.pedals[channel][0];
                    if ((down[channel][0] & bit) && !(sustain & bit)) {
                        sustain |= bit;
                        emit(i,176+channel,64,127);
                    }
                    if (emit(i,status,key,v)) ++port.on;
                });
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
                    if (!(port.channels & (1u<<channel)) && !matches(e.target,port)) continue;
                    if (key == 121) port.pedals[channel][0] = port.pedals[channel][1] = 0;
                    emit(i,status,key,v);
                }
                return;
            }
            visit(e.target,tracks,endpoint,[&](unsigned i){emit(i,status,key,v);});
        });
        held = count;
    }
};
