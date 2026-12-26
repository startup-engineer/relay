// Independent reference for the finite full-source playback contract.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <iostream>
#include "../../Sources/Relay/Transport.h"
int main() {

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
        if (block.running && i!=5) {
            for(unsigned j=0;j<n&&block.start+j<3;++j){
                left[j]=float(1+block.start+j);
                right[j]=-left[j];
            }
            cursor=std::min<uint64_t>(3,block.start+n);
        }
        std::cout<<cursor<<'\n';
        for(unsigned j=0;j<n;++j)std::cout<<left[j]<<' '<<right[j]<<'\n';
    }
}
