// Desktop IPC only. Local UI actions also use desktopCommand, so attribution
// belongs at the boundary, never in a shared edit or render path.
static NSString *const clientPattern=@"^[A-Za-z0-9][A-Za-z0-9_.-]{0,47}$";
static NSDictionary *lastExternal;

static NSDictionary *lastExternalAction(){
 NSString *token=lastExternal[@"operation"];
 if(!token)return lastExternal;
 // A late completion cannot overwrite a newer command or borrow its identity.
 NSMutableDictionary *event=[lastExternal mutableCopy];
 event[@"status"]=operationReceipt(token)[@"status"]?:@"expired";
 return event;
}

static id dispatchDesktop(NSDictionary *q,NSString *client);
static id externalCommand(NSDictionary *q){
 @try{
  NSString *client=q[@"client"];
  if(client){
   require([client isKindOfClass:NSString.class]&&client.length&&client.length<=48&&
           NSEqualRanges([client rangeOfString:clientPattern options:NSRegularExpressionSearch],NSMakeRange(0,client.length)),
           @"Invalid client ID. See commands.client for the format.");
   NSMutableDictionary *payload=[q mutableCopy];
   [payload removeObjectForKey:@"client"];
   q=payload;
  }
  id result=dispatchDesktop(q,client);
  NSString *op=q[@"op"];
  static NSSet *reads=[NSSet setWithArray:@[@"commands",@"record-take",@"record-state",@"effects",@"device",@"range-state",@"range-preview",@"control-state",@"colors",@"project",@"track",@"operation",
                                         @"automation-targets",@"status",@"tracks",@"clip",@"list",@"get"]];
  if([reads containsObject:op]||([op isEqual:@"ui"]&&[q[@"action"] isEqual:@"state"]))return result;
  NSDictionary *response=[result isKindOfClass:NSDictionary.class]?result:nil;
  if(!response[@"error"]){
   NSMutableDictionary *event=[@{@"command":op,@"client":client?:NSNull.null,
                                 @"acceptedAtMs":@(llround(NSDate.date.timeIntervalSince1970*1000))} mutableCopy];
   if([op isEqual:@"ui"])event[@"action"]=q[@"action"];
   if(response[@"operation"])event[@"operation"]=response[@"operation"];
   else event[@"status"]=@"succeeded";
   lastExternal=[event copy];
  }
  return result;
 }@catch(NSException *e){return controlError(e);}
}
