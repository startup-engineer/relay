#pragma once
#include "BeatClock.h"

// Page in absolute tick space. Include the leading partial cycle when a loop
// (for example, three bars) straddles the edge of the eight-bar viewport.
struct Timeline {
 static constexpr unsigned bars=8;
 static constexpr double span=bars*BeatClock::bar;
 double first=0;
 double fraction(double tick)const{return (tick-first)/span;}
 template<class Draw>
 void cycles(double length,bool loop,Draw draw)const{
  if(length<=0)return;
  double start=loop?std::floor(first/length)*length:0;
  for(;start<first+span;start+=length){
   if(start+length>first)draw(start);
   if(!loop)break;
  }
 }
 static Timeline at(double tick){return {std::floor(tick/span)*span};}
};
