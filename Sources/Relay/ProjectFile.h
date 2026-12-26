#pragma once
#include <fcntl.h>
#include <memory>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

// Lock the file itself so aliases (including hard links) and separate checkouts
// contend for the same lease. The kernel drops it on close or process exit.
class ProjectFile {
 int fd=-1;
public:
 using Lease=std::shared_ptr<ProjectFile>;
 ProjectFile()=default;
 ProjectFile(const ProjectFile &)=delete;
 ~ProjectFile(){if(fd>=0)close(fd);}

 bool matches(const struct stat &entry) const{
  struct stat held{};
  return !fstat(fd,&held)&&entry.st_dev==held.st_dev&&entry.st_ino==held.st_ino;
 }
 static Lease acquire(NSString *path,const Lease &current={}){
  auto next=std::make_shared<ProjectFile>();
  next->fd=open(path.fileSystemRepresentation,O_RDONLY|O_NONBLOCK|O_CLOEXEC);
  struct stat file{};
  expect(next->fd>=0&&!fstat(next->fd,&file)&&S_ISREG(file.st_mode),@"io",@"Cannot open project file");
  if(current&&current->matches(file))return current;
  if(flock(next->fd,LOCK_EX|LOCK_NB)){
   expect(errno!=EWOULDBLOCK,@"project_in_use",@"Another session has this project open. Open a separate copy.");
   expect(false,@"io",@"Cannot lock this project file");
  }
  return next;
 }
 void verify(NSString *path) const{
  struct stat file{};
  expect(!stat(path.fileSystemRepresentation,&file)&&matches(file),@"file_changed",@"Project was replaced during loading");
 }
};

// Both the old and new inode must be locked across atomic replacement. Acquire
// the next lease on the staged file before its public name becomes visible.
class ProjectSave {
 NSString *target=nil,*temp=nil;
 struct stat before{};
 ProjectFile::Lease previous,next;
public:
 ProjectSave()=default;
 ProjectSave(const ProjectSave &)=delete;
 ~ProjectSave(){if(temp)unlink(temp.fileSystemRepresentation);}
 void stage(NSString *path,NSData *bytes,const ProjectFile::Lease &active,NSData *baseline,bool create){
  target=path;
  if(!create){
   if(!lstat(path.fileSystemRepresentation,&before)&&S_ISLNK(before.st_mode))
    target=path.stringByResolvingSymlinksInPath;
   if(!lstat(target.fileSystemRepresentation,&before)){
    if(baseline){
     expect(active&&active->matches(before)&&[baseline isEqualToData:[NSData dataWithContentsOfFile:target]],
            @"file_changed",@"Project changed on disk. Use Save As with a new path.");
     previous=active;
    }else previous=ProjectFile::acquire(target,active); // Confirmed desktop Save As replacement.
   }else expect(!baseline&&errno==ENOENT,@"file_changed",@"Project is no longer available");
  }
  NSString *file=[target.stringByDeletingLastPathComponent stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSError *error=nil;
  BOOL staged=[bytes writeToFile:file options:NSDataWritingWithoutOverwriting error:&error];
  expect(staged,@"io",error.localizedDescription?:@"Cannot stage project");
  temp=file;
  next=ProjectFile::acquire(temp);
 }
 ProjectFile::Lease publish(){
  if(previous){
   struct stat now{};
   expect(!lstat(target.fileSystemRepresentation,&now)&&previous->matches(now)&&
          before.st_ctimespec.tv_sec==now.st_ctimespec.tv_sec&&before.st_ctimespec.tv_nsec==now.st_ctimespec.tv_nsec,
          @"file_changed",@"Project changed on disk. Use Save As with a new path.");
  }
  if(renamex_np(temp.fileSystemRepresentation,target.fileSystemRepresentation,previous?0:RENAME_EXCL))
   expect(false,errno==EEXIST?@"exists":@"io",@(strerror(errno)));
  temp=nil;
  return next;
 }
};
