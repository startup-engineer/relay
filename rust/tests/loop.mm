// SampleData.h also declares the macOS decoder. Only its in-memory loop is used.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <iostream>
#include "../../Sources/Relay/Transport.h"
static void check(OSStatus,NSString *) { std::abort(); }
static void require(bool,NSString *) { std::abort(); }
#include "../../Sources/Relay/SampleData.h"

int main() {
    SampleData tiny;
    tiny.pcm={1,-1,2,-2,3,-3}; // tests/engine.mm
    Transport transport;
    size_t cursor=0;
    for (unsigned i=0;i<12;++i) {
        if (i==0 || i==3 || i==8) transport.play();
        if (i==2) transport.pause();
        if (i==7) transport.stop();
        if (i==10) {transport.stop();transport.play();}
        const unsigned n=i==0?5:11;
        const auto block=transport.advance(n);
        float left[11]{},right[11]{};
        if (block.rewind) cursor=0;
        if (block.running && i!=5) cursor=tiny.readLoop(block.start,left,right,n);
        std::cout<<cursor<<'\n';
        for(unsigned j=0;j<n;++j)std::cout<<left[j]<<' '<<right[j]<<'\n';
    }
}
