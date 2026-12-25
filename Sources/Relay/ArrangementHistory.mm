// Main thread only. Each entry holds the patch needed to cross one edge.
// Replaying captures its inverse through the same path as a forward edit.
struct HistoryEdit {
 NSString *client=nil;
 NSDictionary *entry=nil;
 bool redo=false;
};

struct ArrangementHistory {
 NSMutableArray<NSDictionary*> *undo=[NSMutableArray array],*redo=[NSMutableArray array];
 // Index of the saved document in the current branch. A save never rewinds
 // conflict revisions, and an unreachable savepoint must never appear clean.
 NSInteger saved=0;
 void reset(){
  [undo removeAllObjects];[redo removeAllObjects];saved=-1;
 }
 void diverge(){
  [redo removeAllObjects];saved=-1;
 }
 // A source-loop edit after detach conflicts with restoring region mode.
 // Keep newer independent edits, but never replay past that dependency.
 void loopChanged(NSString *track){
  for(NSUInteger n=undo.count;n>0;--n){
   auto entry=undo[n-1];
   if(![entry[@"kind"] isEqual:@"regions"]||!entry[@"patch"][@"changes"][track])continue;
   [undo removeObjectsInRange:NSMakeRange(0,n)];
   break;
  }
 }
 void commit(HistoryEdit edit,NSString *kind,NSDictionary *patch,NSString *message){
  NSMutableArray *destination=undo;
  if(edit.entry){
   if(edit.redo)[redo removeLastObject];
   else{[undo removeLastObject];destination=redo;}
   message=edit.redo?@"Redid arrangement edit":@"Undid arrangement edit";
  }else{
   if(saved>NSInteger(undo.count))saved=-1;
   [redo removeAllObjects];
   if(undo.count>=32){
    [undo removeObjectAtIndex:0];
    if(saved>=0)--saved;
   }
  }
  [destination addObject:@{@"kind":kind,@"patch":patch,@"client":edit.client?:NSNull.null}];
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
