#pragma once
#include <array>
#include <atomic>
#include <memory>

// Track objects stay at stable addresses. Only append can overlap a callback.
// Control takes exclusive render access for swap, move and removal.
class TrackGraph {
    std::array<std::unique_ptr<Track>,32> tracks;
    std::atomic<unsigned> count{0};
public:
    unsigned size() const {return count.load(std::memory_order_acquire);}
    Track *operator[](unsigned i) const {return tracks[i].get();}
    void append(std::unique_ptr<Track> track){
        unsigned i=size();
        require(track&&i<tracks.size(),@"Invalid graph insertion");
        tracks[i]=std::move(track);
        count.store(i+1,std::memory_order_release);
    }
    void swap(TrackGraph &other){
        tracks.swap(other.tracks);
        unsigned old=size();count=other.size();other.count=old;
    }
    void move(unsigned from,unsigned to){
        while(from!=to){
            unsigned next=from<to?from+1:from-1;
            tracks[from].swap(tracks[next]);
            from=next;
        }
    }
    std::unique_ptr<Track> remove(unsigned i){
        auto retired=std::move(tracks[i]);
        unsigned n=size();
        for(unsigned j=i;j+1<n;++j)tracks[j]=std::move(tracks[j+1]);
        count=n-1;
        return retired;
    }
};
