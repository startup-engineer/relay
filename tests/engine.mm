#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
int main(int argc,char **argv){@autoreleasepool{
 desktop=true;project=[RelayProject new];NSString *path=@(argv[1]);
 MidiInbox box;
 std::vector<unsigned> sent;
 auto record=[&](unsigned s,unsigned k,unsigned v){sent.push_back((s<<16)|(k<<8)|v);return 0;};
 box.push(0x20914050);box.push(0x20914000);box.drain(record);
 assert(sent.size()==2&&sent.back()==0x814000&&!box.held[1][64]);
 box.push(0x20914050);box.push(0x20914050);box.drain(record);
 assert(sent.size()==5&&sent[3]==0x814000);
 box.panic=true;box.drain(record);
 assert(!box.held[1][64]&&sent[5]==0xb14000&&sent.back()==0xb17800);
 for(unsigned i=0;i<=MidiInbox::capacity;i++)box.push(0x20914050);
 assert(box.drops==1);box.drain(record);assert(box.tail==box.head.load());
 puts("PASS: MIDI release, repeated key, pedal reset, panic and overflow");
 addTrack(path,@"sample");addTrack(path,@"sample");
 assert(published==2&&voices[0]->pcm.size()>0);
 voices[0]->playing=true;voices[1]->playing=true;
 voices[0]->pcm[0]=.25;voices[1]->pcm[0]=.5;
 float left[256],right[256];
 struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
 assert(!mixTracks(nullptr,nullptr,256,(AudioBufferList*)&buf));
 assert(fabs(left[0]-.45)<.0001&&right[0]==0);
 NSString *dest=[path stringByAppendingString:@".relayproject"];
 saveProject(dest);NSString *key=project.selected;
 replaceProject([RelayProject new]);assert(!published);
 replaceProject([RelayProject read:[NSDictionary dictionaryWithContentsOfFile:dest]]);
 assert(published==2&&[project.selected isEqual:key]&&!voices[0]->playing);
 @try{addTrack(@"/missing.wav",@"sample");assert(false);}@catch(NSException *e){assert(published==2);}
 puts("PASS: sample decode, simultaneous mix, save, reopen, missing source");
}}
