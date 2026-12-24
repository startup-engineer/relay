// Test the shipping MixChannel on a fixed numeric stereo fixture.
#import "../../Sources/Relay/Project.h"
#include <iostream>
#include <iomanip>
int main() {
    MixChannel channels[32];
    std::cout << std::setprecision(9);
    for (unsigned block=0;block<8;++block) {
        bool anySolo=false;
        for (unsigned i=0;i<32;i++) {
            auto &c=channels[i];
            c.gain=float(i%5)/4;
            c.pan=float(int(i%9)-4)/4;
            c.mute=block==2 || (block==3 && i%2==0);
            c.solo=block>=3 && i%(block+1)==0;
            anySolo|=c.solo.load();
        }
        float l[7]{},r[7]{};
        for (unsigned i=0;i<32;++i) {
            float srcL[7],srcR[7];
            for (unsigned j=0;j<7;j++) {
                srcL[j]=float(int((block*7+j)%3)-1);
                srcR[j]=float((block*7+j)%3)/2;
            }
            auto &c=channels[i];
            c.sum(srcL,srcR,l,r,7,anySolo);
            std::cout << c.peak.load() << '\n';
            if (block%2) std::cout << c.meters[0].drain() << ' ' << c.meters[1].drain() << '\n';
        }
        float high=0;
        for (unsigned j=0;j<7;j++) {
            high=std::max({high,std::abs(l[j]),std::abs(r[j])});
            std::cout << std::clamp(l[j],-1.f,1.f) << ' ' << std::clamp(r[j],-1.f,1.f) << '\n';
        }
        std::cout << high << '\n';
    }
}
