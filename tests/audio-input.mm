#import <Foundation/Foundation.h>
#include "../Sources/Relay/AudioInput.h"
#include <cassert>
#include <thread>

static AudioTimeStamp timeAt(double sample,uint64_t host){
    AudioTimeStamp stamp{};
    stamp.mFlags=kAudioTimeStampSampleTimeValid|kAudioTimeStampHostTimeValid;
    stamp.mSampleTime=sample;
    stamp.mHostTime=host;
    return stamp;
}

static void alignment(){
    auto fifo=std::make_unique<AudioInputQueue>(0.5);
    float l[5]={0,0,1,0,0},r[5]={0,-1,0,0,0};
    fifo->push(l,r,5,timeAt(0,100));
    assert(fifo->primed(5)&&!fifo->primed(6));
    auto output=timeAt(100,500);
    float a[5]{},b[5]{};
    assert(fifo->read(a,b,2,&output));
    assert(fifo->lag==200&&a[0]==0&&b[1]==-1);
    output.mHostTime+=4;
    assert(fifo->read(a,b,3,&output));
    assert(fifo->lag==200&&a[0]==1&&b[0]==0);
    fifo->push(l,nullptr,5,timeAt(5,110));
    assert(fifo->read(a,b,5,nullptr));
    for(unsigned j=0;j<5;++j)assert(a[j]==l[j]&&b[j]==l[j]);
    assert(!fifo->read(a,b,1,nullptr)&&fifo->fault);
}

static void failures(){
    float pair[2]={};
    auto fifo=std::make_unique<AudioInputQueue>(1.);
    fifo->push(pair,nullptr,2,timeAt(30,1));
    fifo->push(pair,nullptr,2,timeAt(33,4));
    assert(fifo->fault);
    fifo=std::make_unique<AudioInputQueue>(1.);
    for(unsigned j=0;j<32768;j+=2)fifo->push(pair,nullptr,2,timeAt(j,j));
    assert(!fifo->fault);
    fifo->push(pair,nullptr,2,timeAt(32768,32768));
    assert(fifo->fault);
}

static void wrap(){
    auto fifo=std::make_unique<AudioInputQueue>(1.);
    constexpr unsigned n=147,total=1024;
    std::atomic<unsigned> sent{0},read{0};
    std::thread producer([&]{
        float l[n],r[n];
        for(unsigned i=0;i<total;++i){
            while(i>=read.load()+128)std::this_thread::yield();
            for(unsigned j=0;j<n;++j){l[j]=float(n*i+j);r[j]=-l[j];}
            fifo->push(l,r,n,timeAt(n*i,n*i));
            sent=i+1;
        }
    });
    float l[n],r[n];
    for(unsigned i=0;i<total;++i){
        while(i>=sent.load())std::this_thread::yield();
        assert(fifo->read(l,r,n,nullptr));
        for(unsigned j=0;j<n;++j)assert(l[j]==float(n*i+j)&&r[j]==-l[j]);
        read=i+1;
    }
    producer.join();
}

static void permission(){
    AudioInput stream;
    __block unsigned replies=0;
    auto done=^(NSString *error){assert(error&&NSThread.isMainThread);++replies;};
    stream.begin(44100,done,^(void (^reply)(BOOL)){reply(NO);});
    auto end=[NSDate dateWithTimeIntervalSinceNow:1];
    while(!replies&&end.timeIntervalSinceNow>0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.002]];
    assert(replies==1&&!stream.available());
    __block void (^pending)(BOOL);
    stream.begin(44100,done,^(void (^reply)(BOOL)){pending=reply;});
    stream.close();
    assert(replies==2);
    pending(NO);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(replies==2&&!stream.available());
}

int main(){@autoreleasepool{
    alignment();
    failures();
    wrap();
    permission();
    puts("PASS: injected external audio alignment, mono, stereo, discontinuity, overflow, wrap, permission denial and cancellation");
}}
