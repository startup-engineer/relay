// Offline sampler project preparation and repaint. Never instantiate a plug-in,
// connect an audio device or touch the running session.
#define main hostEntry
#include "../Sources/Relay/main.mm"
#undef main

static double elapsed(double start){return (CACurrentMediaTime()-start)*1000;}

static int measure(NSString *path){
 PreparedProject media;
 media.read(path,rate);
 // Filter both arrays before staging so a mixed project never loads an AU.
 for(NSUInteger i=media.project.tracks.count;i-->0;){
  if([media.project.tracks[i][@"kind"] isEqual:@"sample"])continue;
  [media.project remove:unsigned(i)];
  media.samples.erase(media.samples.begin()+i);
 }
 if(!media.project.tracks.count)return 1;
 engine.project=[RelayProject new];
 double start=CACurrentMediaTime();
 engine.stageProject(media.staged,media.project,&media.samples,rate);
 double stage=elapsed(start);
 start=CACurrentMediaTime();
 auto cold=initialPages(media.project,media.staged,rate,2);
 assert(cold.count==media.project.tracks.count);
 double coldPages=elapsed(start);
 start=CACurrentMediaTime();
 auto pages=initialPages(media.project,media.staged,rate,2);
 assert(pages.count==cold.count);
 double firstPages=elapsed(start);
 start=CACurrentMediaTime();
 engine.installGraph(media.project,media.staged);
 double install=elapsed(start);
 printf("Project read %.3f ms, decode %.3f ms, stage %.3f ms, cold pages %.3f ms, pages @2x %.3f ms, install %.3f ms\n",
        media.readMs,media.decodeMs,stage,coldPages,firstPages,install);
 auto lanes=[NSMutableArray<ClipLane*> array];
 bool solo=anySolo(engine.voices);
 for(unsigned i=0;i<engine.voices.size();++i){
  auto lane=[[ClipLane alloc]initWithFrame:NSMakeRect(0,0,Layout::lane,Layout::row)];
  lane.index=i;lane.quiet=quietLane(*engine.voices[i],solo);
  [lanes addObject:lane];
 }
 auto space=CGColorSpaceCreateDeviceRGB();
 auto ctx=CGBitmapContextCreate(nullptr,Layout::lane,Layout::row,8,0,space,kCGImageAlphaPremultipliedLast);
 CGColorSpaceRelease(space);
 [NSGraphicsContext saveGraphicsState];
 NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
 std::vector<double> ms;
 for(int frame=0;frame<=120;frame++){@autoreleasepool{
  start=CACurrentMediaTime();
  for(ClipLane *lane in lanes)[lane drawRect:lane.bounds];
  CGContextFlush(ctx);
  if(frame)ms.push_back(elapsed(start));
  else printf("%lu sample lanes, first draw %.3f ms\n",lanes.count,elapsed(start));
 }}
 std::sort(ms.begin(),ms.end());
 printf("120 forced repaints, median %.3f ms, p95 %.3f ms\n",ms[60],ms[113]);
 // Force actual rasterization every trial in the same context. Exclude tile
 // allocation, image compositing, cache lookup and first-use AppKit setup.
 ms.clear();
 for(int frame=0;frame<11;frame++){@autoreleasepool{
  start=CACurrentMediaTime();
  for(ClipLane *lane in lanes)[lane paintPage:1 at:0];
  CGContextFlush(ctx);
  ms.push_back(elapsed(start));
 }}
 std::sort(ms.begin(),ms.end());
 printf("Uncached raster median %.3f ms\n",ms[5]);
 [NSGraphicsContext restoreGraphicsState];
 CGContextRelease(ctx);
 return 0;
}

int main(int argc,char **argv){@autoreleasepool{
 if(argc!=2){fprintf(stderr,"Pass a saved project containing sample tracks\n");return 1;}
 rate=44100;
 @try{return measure(@(argv[1]));}
 @catch(NSException *error){fprintf(stderr,"%s\n",error.reason.UTF8String);return 1;}
 @finally{engine.shutdown();}
}}
