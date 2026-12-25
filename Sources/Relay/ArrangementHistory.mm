// Main thread only. Each entry holds the patch needed to cross one edge.
// Replaying captures its inverse through the same path as a forward edit.
struct HistoryEdit {
 NSString *client=nil;
 NSDictionary *entry=nil;
 bool redo=false;
 NSObject *gesture=nil;
};

// Each domain supplies a non-capturing replay function. Only immutable input
// and explicit shared asset references survive a commit, never UI or DSP objects.
#include <variant>
using HistoryApply=void(*)(HistoryEdit);
using HistoryLoad=void(*)(HistoryEdit,void (^)(NSException *));
using HistoryReplay=std::variant<HistoryApply,HistoryLoad>;
@interface HistoryAction : NSObject {
 @public HistoryReplay replay;
}
@property(nonatomic,copy) NSString *kind,*client;
@property(nonatomic,copy) NSDictionary *patch;
@property(nonatomic,strong) NSObject *gesture;
@property(nonatomic,copy) NSArray<RegionAsset*> *assets;
@property(nonatomic) size_t archiveBytes;
@end
@implementation HistoryAction
@end

struct ArrangementHistory {
 using Stack=NSMutableArray<HistoryAction*>;
 Stack *undo=[NSMutableArray array],*redo=[NSMutableArray array];
 NSInteger saved=0;
 static constexpr NSUInteger actionLimit=32;
 size_t mediaLimit=256ull*1024*1024,mediaBytes=0;
 NSCountedSet *retained=[NSCountedSet set];

 void remove(Stack *stack,NSUInteger i){
  mediaBytes-=stack[i].archiveBytes;
  for(RegionAsset *asset in stack[i].assets){
   [retained removeObject:asset];
   if(![retained countForObject:asset])mediaBytes-=asset.storageBytes;
  }
  [stack removeObjectAtIndex:i];
 }
 void clear(Stack *stack){
  while(stack.count)remove(stack,stack.count-1);
 }
 void reset(){
  clear(undo);clear(redo);saved=-1;
 }
 void diverge(){
  clear(redo);saved=-1;
 }
 void commit(HistoryEdit edit,NSString *kind,NSDictionary *patch,NSString *message,
             HistoryReplay replay,NSArray<RegionAsset*> *assets=nil,size_t archiveBytes=0){
  // Each drag has a unique identity. An intervening edit, replay or save
  // ends the group. Every live update still advances the conflict revision.
  if(edit.gesture&&undo.lastObject.gesture==edit.gesture&&!redo.count&&saved!=NSInteger(undo.count)){
   notifyChange(message,true);
   return;
  }
  HistoryAction *action=[HistoryAction new];
  action.gesture=edit.gesture;
  action.kind=kind;action.client=edit.client;action.patch=patch;
  action->replay=replay;action.assets=assets;
  Stack *destination=undo;
  if(edit.entry){
   Stack *source=edit.redo?redo:undo;
   remove(source,source.count-1);
   if(!edit.redo)destination=redo;
   message=edit.redo?@"Redid project edit":@"Undid project edit";
  }else{
   if(saved>NSInteger(undo.count))saved=-1;
   clear(redo);
  }
  action.archiveBytes=archiveBytes;mediaBytes+=archiveBytes;
  for(RegionAsset *asset in action.assets){
   if(![retained countForObject:asset])mediaBytes+=asset.storageBytes;
   [retained addObject:asset];
  }
  [destination addObject:action];
  // Drop only the far end of this path. Skipping a middle edge would
  // allow replay against a document it was never prepared for.
  while(destination.count>actionLimit||mediaBytes>mediaLimit){
   remove(destination,0);
   if(destination==undo&&saved>=0)--saved;
   if(saved>NSInteger(undo.count+redo.count))saved=-1;
  }
  notifyChange(message,saved!=NSInteger(undo.count));
 }
};
static ArrangementHistory history;

// Unsupported document edits invalidate the redo branch and any savepoint
// that would require undoing those edits. Independent patches still work.
static void changed(NSString *message){
 history.diverge();
 notifyChange(message,true);
}
