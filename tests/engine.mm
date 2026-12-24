#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main
#include <cassert>
int main(int argc,char **argv){@autoreleasepool{
 desktop=true;engine.project=[RelayProject new];NSString *path=@(argv[1]);
 engine.addTrack(path,@"sample");engine.addTrack(path,@"sample");
 assert(engine.published==2&&engine.voices[0]->pcm.size()>0);
 engine.voices[0]->playing=true;engine.voices[1]->playing=true;
 engine.voices[0]->pcm[0]=.25;engine.voices[1]->pcm[0]=.5;
 float left[256],right[256];
 struct {UInt32 count;AudioBuffer ch[2];} buf={2,{{1,sizeof(left),left},{1,sizeof(right),right}}};
 assert(!mixTracks(nullptr,nullptr,256,(AudioBufferList*)&buf));
 assert(fabs(left[0]-.45)<.0001&&right[0]==0);
 NSString *dest=[path stringByAppendingString:@".relayproject"];
 engine.saveProject(dest);NSString *key=engine.project.selected;
 engine.replaceProject([RelayProject new]);assert(!engine.published);
 engine.replaceProject([RelayProject read:[NSDictionary dictionaryWithContentsOfFile:dest]]);
 assert(engine.published==2&&[engine.project.selected isEqual:key]&&!engine.voices[0]->playing);
 @try{engine.addTrack(@"/missing.wav",@"sample");assert(false);}@catch(NSException *e){assert(engine.published==2);}
 engine.removeTrack(0);
 assert(engine.published==1&&engine.current()==engine.voices[0].get());
 assert([engine.project.selected isEqual:key]);
 auto invalid=[RelayProject new];[invalid add:@"/missing.wav" kind:@"sample"];
 @try{engine.replaceProject(invalid);assert(false);}@catch(NSException *e){assert(engine.published==1&&[engine.project.selected isEqual:key]);}
 puts("PASS: sample decode, simultaneous mix, save, reopen, missing source");
}}
