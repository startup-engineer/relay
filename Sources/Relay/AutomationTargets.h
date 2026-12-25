#pragma once

namespace Automation {
static Instrument *unitFor(Track &voice,NSDictionary *target){
 if([target[@"kind"] isEqual:@"instrument"])return voice.instrument.unit?&voice.instrument:nullptr;
 if([target[@"kind"] isEqual:@"insert"]){
  for(auto &fx:voice.rack.devices)
   if([fx->descriptor[@"id"] isEqual:target[@"device"]])return &fx->au;
 }
 return nullptr;
}
static NSDictionary *parameterInfo(Instrument &unit,NSDictionary *target){
 for(NSDictionary *p in unit.params)
  if([p[@"id"] isEqual:target[@"parameter"]]&&[p[@"automatable"] boolValue])return p;
 return nil;
}
static void validateBindings(NSArray *lanes,Track &voice){
 for(NSDictionary *lane in lanes){
  NSDictionary *target=lane[@"target"];
  if(!target[@"parameter"])continue;
  Instrument *unit=unitFor(voice,target);
  NSDictionary *p=unit?parameterInfo(*unit,target):nil;
  require(p&&validPoints(lane[@"points"],[p[@"min"] doubleValue],[p[@"max"] doubleValue],[p[@"discrete"] boolValue]),
          @"Automation parameter is unavailable or has an incompatible range");
 }
}
}
