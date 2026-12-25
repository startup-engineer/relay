#pragma once
#import <AVFoundation/AVCaptureDevice.h>
#import <AVFoundation/AVMediaFormat.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <unistd.h>

// Single AUHAL producer, single output-render consumer. Never overwrite an
// unread frame. A discontinuity invalidates this stream until a fresh open.
class AudioInputQueue {
    static_assert(std::atomic<uint64_t>::is_always_lock_free);
    struct Frame { float l,r; double time; };
    static constexpr unsigned capacity=32768;
    Frame buffer[capacity]{};
    alignas(64) std::atomic<uint64_t> written{0};
    alignas(64) std::atomic<uint64_t> consumed{0};
    bool haveSampleTime=false;
    double nextSample=0;
    double framesPerTick;
public:
    std::atomic<bool> fault{false};
    std::atomic<unsigned> lag{0};
    explicit AudioInputQueue(double scale):framesPerTick(scale){}
    bool primed(unsigned count)const noexcept {return written.load()>=count;}
    void push(const float *l,const float *r,unsigned n,const AudioTimeStamp &ts) noexcept {
        if(fault.load(std::memory_order_relaxed))return;
        uint64_t start=written.load(std::memory_order_relaxed);
        bool stamped=ts.mFlags&kAudioTimeStampSampleTimeValid;
        if(n>capacity||start+n-consumed.load(std::memory_order_acquire)>capacity||
           (stamped&&haveSampleTime&&std::abs(ts.mSampleTime-nextSample)>0.5)){
            fault=true;
            return;
        }
        haveSampleTime=stamped;
        nextSample=ts.mSampleTime+n;
        bool timed=ts.mFlags&kAudioTimeStampHostTimeValid;
        double t=ts.mHostTime*framesPerTick;
        for(unsigned j=0;j<n;++j)
            buffer[(start+j)%capacity]={l[j],r?r[j]:l[j],timed?t+j:-1};
        written.store(start+n,std::memory_order_release);
    }
    bool read(float *l,float *r,unsigned n,const AudioTimeStamp *ts) noexcept {
        if(!n)return true;
        uint64_t start=consumed.load(std::memory_order_relaxed);
        if(fault.load()||written.load(std::memory_order_acquire)-start<n){
            fault=true;
            return false;
        }
        double inputTime=buffer[start%capacity].time;
        if(inputTime>=0&&ts&&(ts->mFlags&kAudioTimeStampHostTimeValid)){
            double delta=ts->mHostTime*framesPerTick-inputTime;
            if(delta>=0&&delta<UINT32_MAX)lag.store(unsigned(delta+0.5),std::memory_order_relaxed);
        }
        for(unsigned j=0;j<n;++j){
            auto frame=buffer[(start+j)%capacity];
            l[j]=frame.l;
            r[j]=frame.r;
        }
        consumed.store(start+n,std::memory_order_release);
        return true;
    }
};

// Device setup and teardown run on a serial worker. Only an explicit begin()
// requests microphone access. There is no input device at application launch.
class AudioInput {
    struct Device {
        static constexpr unsigned limit=8192;
        AudioUnit unit=nullptr;
        AudioInputQueue fifo;
        unsigned channels=0;
        float scratch[2][limit]{};

        explicit Device(double hz):fifo(scale(hz)){}
        static double scale(double hz){
            mach_timebase_info_data_t tb{};
            mach_timebase_info(&tb);
            return hz*1e-9*tb.numer/tb.denom;
        }
        static OSStatus receive(void *ctx,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,
                                UInt32,UInt32 n,AudioBufferList *){
            auto &device=*static_cast<Device*>(ctx);
            if(device.fifo.fault.load(std::memory_order_relaxed)||!n)return noErr;
            if(n>limit||!ts){device.fifo.fault=true;return noErr;}
            struct {UInt32 count;AudioBuffer data[2];} list{device.channels,{}};
            for(unsigned c=0;c<device.channels;++c)
                list.data[c]={1,UInt32(n*sizeof(float)),device.scratch[c]};
            if(AudioUnitRender(device.unit,flags,ts,1,n,reinterpret_cast<AudioBufferList*>(&list))||
               list.count!=device.channels){device.fifo.fault=true;return noErr;}
            for(unsigned c=0;c<device.channels;++c){
                if(list.data[c].mData!=device.scratch[c]||list.data[c].mDataByteSize<n*sizeof(float)){
                    device.fifo.fault=true;
                    return noErr;
                }
            }
            device.fifo.push(device.scratch[0],device.channels==2?device.scratch[1]:nullptr,n,*ts);
            return noErr;
        }
        static AudioDeviceID defaultDevice(AudioObjectPropertySelector selector){
            AudioDeviceID id=kAudioObjectUnknown;
            AudioObjectPropertyAddress addr={selector,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
            UInt32 size=sizeof(id);
            if(AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,nullptr,&size,&id))return kAudioObjectUnknown;
            return id;
        }
        static unsigned quantum(AudioDeviceID id){
            AudioObjectPropertyAddress addr={kAudioDevicePropertyBufferFrameSize,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
            UInt32 n=0,size=sizeof(n);
            if(AudioObjectGetPropertyData(id,&addr,0,nullptr,&size,&n))return 0;
            return n;
        }
        NSString *start(double hz,unsigned &prime){
            auto id=defaultDevice(kAudioHardwarePropertyDefaultInputDevice);
            if(id==kAudioObjectUnknown)return @"No default audio input device";
            unsigned in=quantum(id),out=quantum(defaultDevice(kAudioHardwarePropertyDefaultOutputDevice));
            if(!in||!out||in>limit||out>limit)return @"Unsupported audio buffer size";
            prime=in+out;
            AudioComponentDescription desc={kAudioUnitType_Output,kAudioUnitSubType_HALOutput,kAudioUnitManufacturer_Apple,0,0};
            auto component=AudioComponentFindNext(nullptr,&desc);
            if(!component||AudioComponentInstanceNew(component,&unit))return @"Cannot create audio input";
            UInt32 yes=1,no=0;
            if(AudioUnitSetProperty(unit,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Input,1,&yes,sizeof(yes))||
               AudioUnitSetProperty(unit,kAudioOutputUnitProperty_EnableIO,kAudioUnitScope_Output,0,&no,sizeof(no))||
               AudioUnitSetProperty(unit,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,&id,sizeof(id)))
                return @"Cannot open the default audio input";
            AudioStreamBasicDescription fmt{};
            UInt32 size=sizeof(fmt);
            if(AudioUnitGetProperty(unit,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Input,1,&fmt,&size)||!fmt.mChannelsPerFrame)
                return @"No audio input channels available";
            if(fmt.mSampleRate!=hz)return @"Match input and output sample rates in Audio MIDI Setup";
            channels=std::min(2u,fmt.mChannelsPerFrame);
            bool map=fmt.mChannelsPerFrame>channels;
            fmt={hz,kAudioFormatLinearPCM,kAudioFormatFlagsNativeFloatPacked|kAudioFormatFlagIsNonInterleaved,4,1,4,channels,32,0};
            SInt32 pair[2]={0,1};
            AURenderCallbackStruct cb={receive,this};
            if(AudioUnitSetProperty(unit,kAudioUnitProperty_StreamFormat,kAudioUnitScope_Output,1,&fmt,sizeof(fmt))||
               (map&&AudioUnitSetProperty(unit,kAudioOutputUnitProperty_ChannelMap,kAudioUnitScope_Output,1,pair,sizeof(pair)))||
               AudioUnitSetProperty(unit,kAudioOutputUnitProperty_SetInputCallback,kAudioUnitScope_Global,0,&cb,sizeof(cb))||
               AudioUnitInitialize(unit)||AudioOutputUnitStart(unit))
                return @"Cannot start audio input";
            return nil;
        }
        void stop(){
            if(!unit)return;
            AudioOutputUnitStop(unit);
            AudioUnitUninitialize(unit);
            AudioComponentInstanceDispose(unit);
            unit=nullptr;
        }
    };
public:
    using Completion=void (^)(NSString *);
    using Authorization=void (^)(void (^)(BOOL));
private:
    struct State {
        std::atomic<unsigned> serial{0};
        std::atomic<bool> reading{false};
        std::atomic<Device*> active{nullptr};
        // Readers may query these immediately after releasing the device claim.
        std::atomic<unsigned> lag{0},channels{0};
        std::atomic<bool> failed{false};
        Completion pending=nil;
    };
    std::shared_ptr<State> state=std::make_shared<State>();
    static dispatch_queue_t worker(){
        static auto queue=dispatch_queue_create("local.reet.Relay.input",DISPATCH_QUEUE_SERIAL);
        return queue;
    }
    static void retire(std::shared_ptr<State> s,Device *device){
        if(!device)return;
        dispatch_async(worker(),^{
            device->stop();
            while(s->reading.load())usleep(1000);
            delete device;
        });
    }
    static void complete(std::shared_ptr<State> s,NSString *error){
        auto callback=s->pending;
        s->pending=nil;
        if(callback)callback(error);
    }
    static void authorize(void (^reply)(BOOL)){
        auto status=[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
        if(status==AVAuthorizationStatusNotDetermined)
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:reply];
        else reply(status==AVAuthorizationStatusAuthorized);
    }
public:
    AudioInput()=default;
    AudioInput(const AudioInput&)=delete;
    ~AudioInput(){close();}
    void begin(double hz,Completion callback,Authorization permission=nil){
        auto s=state;
        if(s->pending||s->active.load()){
            callback(@"Audio input already active or starting");
            return;
        }
        unsigned token=++s->serial;
        s->pending=callback;
        auto reply=^(BOOL allowed){
            dispatch_async(dispatch_get_main_queue(),^{
                if(token!=s->serial)return;
                if(!allowed){complete(s,@"Allow Relay microphone access in System Settings");return;}
                dispatch_async(worker(),^{
                    if(token!=s->serial)return;
                    auto *d=new Device(hz);
                    unsigned prime=0;
                    NSString *error=d->start(hz,prime);
                    if(!error){
                        for(int i=0;i<400&&token==s->serial&&!d->fifo.fault&&!d->fifo.primed(prime);++i)usleep(5000);
                        if(d->fifo.fault||!d->fifo.primed(prime))error=@"No stable audio input signal";
                    }
                    dispatch_async(dispatch_get_main_queue(),^{
                        bool current=token==s->serial;
                        if(error||!current)retire(s,d);
                        else {
                            s->lag=0;
                            s->failed=false;
                            s->channels=d->channels;
                            s->active=d;
                        }
                        if(current)complete(s,error);
                    });
                });
            });
        };
        if(permission)permission(reply);
        else authorize(reply);
    }
    void close(){
        ++state->serial;
        retire(state,state->active.exchange(nullptr));
        complete(state,@"Audio input cancelled");
    }
    // One serial render consumer. Sequentially consistent publication ensures
    // retire() sees the claim or read() sees the detached device.
    bool read(float *l,float *r,unsigned n,const AudioTimeStamp *ts) noexcept {
        state->reading=true;
        auto *d=state->active.load();
        bool ok=d&&d->fifo.read(l,r,n,ts);
        if(d){
            state->lag.store(d->fifo.lag.load(std::memory_order_relaxed),std::memory_order_relaxed);
            if(!ok)state->failed=true;
        }
        state->reading=false;
        return ok;
    }
    bool available() const noexcept {return state->active.load()!=nullptr;}
    bool failed() const noexcept {return available()&&state->failed.load();}
    unsigned lagFrames() const noexcept {return available()?state->lag.load():0;}
    unsigned channels() const noexcept {return available()?state->channels.load():0;}
};
