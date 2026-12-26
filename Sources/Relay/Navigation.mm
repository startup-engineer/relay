// Z and X change the viewport only. A selection and a playback cue can
// coexist, and neither one changes when the producer inspects a detail.
enum class Navigation {In,Out,Fit,Selection,Restore,Follow};
static const Shortcut<Navigation> navigationKeys[]={
 {Navigation::In,@"Zoom In",@"+",0},
 {Navigation::Out,@"Zoom Out",@"-",0},
 {Navigation::Fit,@"Fit Arrangement Width",@"w",0},
 {Navigation::Selection,@"Zoom to Selection",@"z",0},
 {Navigation::Restore,@"Restore Previous Zoom",@"x",0},
 {Navigation::Follow,@"Follow Playback",@"f",NSEventModifierFlagShift|NSEventModifierFlagOption}
};
static void addNavigationItems(NSMenu *menu){
 for(auto &binding:navigationKeys)binding.addTo(menu,@selector(navigate:));
 [menu addItem:NSMenuItem.separatorItem];
}

static std::optional<Timeline> previousZoom;
static std::optional<Timeline> selectionView(){
 uint64_t start,end;
 if(clipBounds){
  start=[clipBounds[@"startTick"] unsignedLongLongValue];end=[clipBounds[@"endTick"] unsignedLongLongValue];
 }else if(rangeSelection){
  start=[rangeSelection[@"startTick"] unsignedLongLongValue];
  end=[rangeSelection[@"endTick"] unsignedLongLongValue];
 }else if(!focusedClipTicks(start,end))return {};
 if(end<=start)return {};
 double duration=std::max<double>(BeatClock::ppq,end-start);
 return Timeline{std::max(0.,(double(start)+end-duration)/2),duration};
}
static bool validateNavigationItem(NSMenuItem *item){
 auto command=Navigation(item.tag);
 if(command==Navigation::Follow)item.state=ruler.following;
 if(!projectKeysAllowed())return false;
 if(command==Navigation::Selection)return selectionView().has_value();
 if(command==Navigation::Restore)return previousZoom.has_value();
 return true;
}
static bool navigate(Navigation command,bool repeat){
 if(!projectKeysAllowed())return false;
 if(repeat&&command!=Navigation::In&&command!=Navigation::Out)return true;
 switch(command){
  case Navigation::In:[ruler zoomStep:1];break;
  case Navigation::Out:[ruler zoomStep:-1];break;
  case Navigation::Fit:[ruler zoomStep:0];break;
  case Navigation::Follow:[studio followTimeline:nil];break;
  case Navigation::Restore:
  case Navigation::Selection:{
   bool restore=command==Navigation::Restore;
   auto next=restore?previousZoom:selectionView();
   if(!next)return false;
   cancelMotion(ruler);ruler.following=NO;
   if(restore)previousZoom.reset();
   else if(next->first!=ruler.first||next->duration!=ruler.duration)
    previousZoom=Timeline{ruler.first,ruler.duration};
   [ruler setViewport:*next];
   break;
  }
 }
 return true;
}
static bool handleNavigationKey(NSEvent *event){
 auto command=shortcutFor(event,navigationKeys);
 return command&&navigate(*command,event.isARepeat);
}
