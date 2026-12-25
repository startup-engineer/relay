#pragma once
// Addresses are stable. An index is only a destination, never a target.
// Removal records the slot here. The host attaches live state before retirement.
struct InsertEdit {
 NSArray *order;
 NSDictionary *inverse;
};
static InsertEdit planInsert(NSArray *order,NSString *action,NSString *device,NSDictionary *options){
 NSMutableArray *next=[order mutableCopy]?:[NSMutableArray array];
 NSUInteger slot=[[next valueForKey:@"id"] indexOfObject:device];
 auto invalid=[](NSString *why){[NSException raise:NSInvalidArgumentException format:@"%@",why];};
 if([action isEqual:@"add"]){
  NSNumber *index=options[@"index"]?:@(next.count);
  if(slot!=NSNotFound||next.count>=32||!integerIn(index,0,unsigned(next.count))||
     ![device isEqual:options[@"descriptor"][@"id"]])invalid(@"Invalid insert or destination");
  [next insertObject:options[@"descriptor"] atIndex:index.unsignedIntValue];
  return {[next copy],@{@"action":@"remove"}};
 }
 if(slot==NSNotFound)invalid(@"Unknown insert");
 NSDictionary *old=next[slot];
 if([action isEqual:@"remove"]){
  [next removeObjectAtIndex:slot];
  return {[next copy],@{@"action":@"add",@"index":@(slot)}};
 }
 if([action isEqual:@"move"]){
  if(!integerIn(options[@"index"],0,unsigned(next.count-1)))invalid(@"Invalid destination slot");
  [next removeObjectAtIndex:slot];
  [next insertObject:old atIndex:[options[@"index"] unsignedIntValue]];
  return {[next copy],@{@"action":@"move",@"index":@(slot)}};
 }
 if(![action isEqual:@"bypass"]||!clipFlag(options[@"bypass"]))invalid(@"Expected bypass boolean");
 NSMutableDictionary *updated=[old mutableCopy];
 updated[@"bypass"]=options[@"bypass"];
 next[slot]=[updated copy];
 return {[next copy],@{@"action":@"bypass",@"bypass":old[@"bypass"]}};
}
