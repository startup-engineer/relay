#pragma once
#include "BeatClock.h"
#include <algorithm>

// Page in absolute tick space. Include the leading partial cycle when a loop
// (for example, three bars) straddles the edge of the viewport.
struct Timeline {
 static constexpr unsigned bars=8;
 static constexpr double span=bars*BeatClock::bar;
 double first=0,duration=span;
 Timeline zoom(double factor,double anchor,double maximum)const{
  double next=std::clamp(std::round(duration/factor),double(BeatClock::ppq),maximum);
  return {std::max(0.,first+(duration-next)*anchor),next};
 }
 // Absolute musical divisions keep the ruler and adjacent cached tiles aligned.
 double division()const{
  double step=BeatClock::bar;
  while(duration/step>10)step*=2;
  while(duration/step<4)step/=2;
  return step;
 }
 double fraction(double tick)const{return (tick-first)/duration;}
 template<class Draw>
 void cycles(double length,bool loop,Draw draw)const{
  if(length<=0)return;
  double start=loop?std::floor(first/length)*length:0;
  for(;start<first+duration;start+=length){
   if(start+length>first)draw(start);
   if(!loop)break;
  }
 }
 static Timeline at(double tick,double width=span){return {std::floor(tick/width)*width,width};}
};
