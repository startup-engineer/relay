#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AudioToolbox.h>
#include <cassert>
static void check(OSStatus result,NSString*){assert(!result);}
static void require(bool ok,NSString*){assert(ok);}
#include "../Sources/Relay/SampleData.h"
#include "../Sources/Relay/StereoPath.mm"
#include <chrono>

// Adversarial non-musical visual fixture. No output device or sample files.
int main(){@autoreleasepool{
 SampleData data;
 data.pcm.resize(2*720000);
 for(size_t i=0;i<data.pcm.size()/2;i++){
  data.pcm[2*i]=i%2?.92f:-.92f;
  data.pcm[2*i+1]=i%2?.28f:-.28f;
 }
 data.waveform.build(data.pcm);
 for(int width:{676,1028}){
  int height=width==676?64:128;
  auto space=CGColorSpaceCreateDeviceRGB();
  auto ctx=CGBitmapContextCreate(nullptr,width*2,height*2,8,0,space,kCGImageAlphaPremultipliedLast);
  CGColorSpaceRelease(space);assert(ctx);
  CGContextScaleCTM(ctx,2,2);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext=[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
  auto start=std::chrono::steady_clock::now();
  auto trace=stereoPath(data,{0,720000},NSMakeRect(0,0,width,height),2);
  [trace drawWithColor:NSColor.blackColor];
  CGContextFlush(ctx);
  double ms=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
  printf("Dense stereo %dpt @2x including rasterization: %.3f ms\n",width,ms);fflush(stdout);
  auto covered=[&](int x,int y){
   return ((unsigned char*)CGBitmapContextGetData(ctx))[(2*height-1-y)*CGBitmapContextGetBytesPerRow(ctx)+4*x+3]!=0;
  };
  for(int x=1;x<2*width-1;x++){
   assert(covered(x,height/4)&&covered(x,3*height/2));
   assert(!covered(x,5*height/4));
  }
  [NSGraphicsContext restoreGraphicsState];CGContextRelease(ctx);
 }
}}
