#pragma once
#include "Midi.h"
#include <vector>

// The device queue owns the table. Enumeration order can change without
// changing an existing source's slot or the lifetime of its pressed notes.
class MidiSources {
    std::array<uint32_t,64> endpoints{};
public:
    template<class Connect, class Disconnect>
    unsigned reconcile(MidiRouter &router, const std::vector<uint32_t> &online,
                       uint32_t removed, Connect connect, Disconnect disconnect) {
        for (unsigned slot=0; slot<endpoints.size(); ++slot) {
            auto &id = endpoints[slot];
            if (!id) continue;
            if (id != removed && std::find(online.begin(),online.end(),id) != online.end()) continue;
            router.disconnect(slot);
            disconnect(id);
            id = 0;
        }
        for (auto id : online) {
            if (!id || std::find(endpoints.begin(),endpoints.end(),id) != endpoints.end()) continue;
            auto free = std::find(endpoints.begin(),endpoints.end(),0);
            if (free == endpoints.end()) break;
            unsigned slot = unsigned(free - endpoints.begin());
            if (connect(id,router.sourceToken(slot))) *free = id;
        }
        return unsigned(endpoints.size() - std::count(endpoints.begin(),endpoints.end(),0));
    }
};
