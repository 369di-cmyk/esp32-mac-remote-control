#import <Cocoa/Cocoa.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

#import "../common/SetupWindow.h"

@interface SleepSyncDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property NSWindow *window;
@property SetupRow *folderRow;
@property SetupRow *receiverRow;
@property SetupRow *onlineRow;
@property NSMenuItem *summaryItem;
@property NSMenuItem *idleItem;
@property NSStatusItem *item;
@property NSURL *cloud;
@property BOOL scoped;
@property NSTimer *timer;
@property NSInteger idleMinutes;  // The last setting confirmed by the receiver, or 0.
@property NSInteger pendingMinutes;  // Chosen in the menu and not answered yet, or 0.
@property NSDate *pendingSince;
@property NSString *receipt;  // The receiver's latest answer.
@end
@implementation SleepSyncDelegate
- (NSString *)cloudPath { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Mobile Documents/iCloud~is~workflow~my~workflows/Documents/MacSleepControl"]; }
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [self buildMenu];
    [self buildWindow];
    NSData *data=[[NSUserDefaults standardUserDefaults] dataForKey:@"DedicatedSyncFolderBookmark"];
    if(data){
        BOOL stale=NO; NSError *error=nil;
        NSURL *url=[NSURL URLByResolvingBookmarkData:data options:NSURLBookmarkResolutionWithSecurityScope|NSURLBookmarkResolutionWithoutUI relativeToURL:nil bookmarkDataIsStale:&stale error:&error];
        if(url && [url.URLByStandardizingPath.path isEqualToString:self.cloudPath]){
            self.cloud=url;self.scoped=[url startAccessingSecurityScopedResource];
            if(stale)[self saveBookmark:url error:nil];
            [self syncNow:nil];
        } else { [self showSettings:nil]; }
    } else { [self showSettings:nil]; }
    self.timer=[NSTimer scheduledTimerWithTimeInterval:5 target:self selector:@selector(syncNow:) userInfo:nil repeats:YES];
    self.timer.tolerance=1;
    // Answer a waiting online query right after the Mac wakes instead of at the next tick.
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(syncNow:) name:NSWorkspaceDidWakeNotification object:nil];
}
- (void)buildMenu {
    self.item=[[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    NSMenu *menu=[NSMenu new];menu.autoenablesItems=NO;
    self.summaryItem=[menu addItemWithTitle:@"" action:NULL keyEquivalent:@""];self.summaryItem.enabled=NO;
    [menu addItem:NSMenuItem.separatorItem];
    self.idleItem=[menu addItemWithTitle:@"闲置多久后睡眠" action:NULL keyEquivalent:@""];
    self.idleItem.image=SetupSymbol(@"timer",nil);
    NSMenu *idle=[NSMenu new];idle.autoenablesItems=NO;
    for(NSNumber *minutes in @[@20,@30,@50,@60,@120,@180,@240,@300]){
        NSInteger value=minutes.integerValue;
        NSString *title=value<120?[NSString stringWithFormat:@"%ld 分钟",(long)value]:[NSString stringWithFormat:@"%ld 小时",(long)value/60];
        NSMenuItem *choice=[idle addItemWithTitle:title action:@selector(chooseIdle:) keyEquivalent:@""];
        choice.target=self;choice.tag=value;
    }
    self.idleItem.submenu=idle;
    NSMenuItem *now=[menu addItemWithTitle:@"立即同步" action:@selector(syncNow:) keyEquivalent:@"r"];now.target=self;
    now.image=SetupSymbol(@"arrow.clockwise",nil);
    NSMenuItem *settings=[menu addItemWithTitle:@"设置…" action:@selector(showSettings:) keyEquivalent:@","];settings.target=self;
    settings.image=SetupSymbol(@"gearshape",nil);
    [menu addItem:NSMenuItem.separatorItem];
    NSMenuItem *quit=[menu addItemWithTitle:@"退出 Mac 睡眠同步" action:@selector(quitApp:) keyEquivalent:@"q"];quit.target=self;
    self.item.menu=menu;
    [self summarize:@"尚未连接 iCloud 文件夹" symbol:@"moon.zzz"];
}
/// Menu bar icon, tooltip and the first menu line always say the same thing.
- (void)summarize:(NSString *)text symbol:(NSString *)symbol {
    self.summaryItem.title=text;
    NSImage *image=SetupSymbol(symbol,text);image.template=YES;
    self.item.button.image=image;
    self.item.button.toolTip=[@"Mac 睡眠同步：" stringByAppendingString:text];
    self.idleItem.enabled=self.cloud!=nil;
    for(NSMenuItem *choice in self.idleItem.submenu.itemArray)
        choice.state=choice.tag==self.idleMinutes?NSControlStateValueOn:NSControlStateValueOff;
}
- (void)buildWindow {
    NSButton *connect=[NSButton buttonWithTitle:@"选择文件夹…" target:self action:@selector(connect:)];
    self.folderRow=[SetupRow rowWithTitle:@"iCloud 文件夹" accessory:connect];
    [self.folderRow show:SetupNeedsAttention detail:@"请选择 iCloud 云盘 → Shortcuts → MacSleepControl。只需要这一个文件夹，不需要完全磁盘访问权限。"];
    self.receiverRow=[SetupRow rowWithTitle:@"睡眠设置接收器" accessory:nil];
    [self.receiverRow show:SetupWaiting detail:@"连接文件夹后显示最近一次执行结果。"];
    self.onlineRow=[SetupRow rowWithTitle:@"在线查询" accessory:nil];
    [self.onlineRow show:SetupWaiting detail:@"尚未收到手机的查询。"];
    NSButton *done=[NSButton buttonWithTitle:@"完成" target:self action:@selector(hideWindow:)];
    self.window=SetupWindow(@"Mac 睡眠同步",500,@[
        SetupHeading(@"moon.zzz.fill",@"用手机控制 Mac 睡眠",@"接收快捷指令发来的睡眠、闲置时间和在线查询请求。关闭窗口后继续在菜单栏运行。"),
        SetupGroup(@[self.folderRow,self.receiverRow,self.onlineRow]),
        SetupFooter(@[],done),
    ]);
}
/// Same request the iPhone Shortcut writes, so the receiver applies its usual checks.
- (void)chooseIdle:(NSMenuItem *)choice {
    if(!self.cloud)return;
    NSString *request=[NSString stringWithFormat:@"%ld|%09u",(long)choice.tag,arc4random_uniform(1000000000)];
    NSError *error=nil;
    if(![self replace:[request dataUsingEncoding:NSUTF8StringEncoding] at:[self.cloud URLByAppendingPathComponent:@"request.txt"] error:&error]){[self showError:error];return;}
    self.pendingMinutes=choice.tag;self.pendingSince=NSDate.date;
    [self syncNow:nil];
}
- (void)showSettings:(id)sender { [NSApp activateIgnoringOtherApps:YES];[self.window makeKeyAndOrderFront:nil]; }
- (void)hideWindow:(id)sender { [self.window orderOut:nil]; }
- (void)quitApp:(id)sender { [NSApp terminate:nil]; }
- (BOOL)saveBookmark:(NSURL *)url error:(NSError **)error {
    NSData *data=[url bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope includingResourceValuesForKeys:nil relativeToURL:nil error:error];
    if(!data)return NO;
    [[NSUserDefaults standardUserDefaults] setObject:data forKey:@"DedicatedSyncFolderBookmark"];return YES;
}
- (void)connect:(id)sender {
    NSOpenPanel *p=[NSOpenPanel openPanel];
    p.title=@"选择 MacSleepControl 专用文件夹";p.message=@"仅授予此睡眠同步文件夹的访问权限。";p.prompt=@"连接此文件夹";
    p.canChooseDirectories=YES;p.canChooseFiles=NO;p.allowsMultipleSelection=NO;p.canCreateDirectories=NO;
    p.directoryURL=[NSURL fileURLWithPath:self.cloudPath isDirectory:YES];
    if([p runModal]!=NSModalResponseOK)return;
    NSURL *url=p.URL;
    if(![url.URLByStandardizingPath.path isEqualToString:self.cloudPath]){[self.folderRow show:SetupNeedsAttention detail:@"选择的不是专用文件夹。请选择 iCloud 云盘 → Shortcuts → MacSleepControl。"];return;}
    NSError *error=nil;
    if(![self saveBookmark:url error:&error]){[self.folderRow show:SetupNeedsAttention detail:[@"连接失败：" stringByAppendingString:error.localizedDescription?:@"无法保存访问权限。"]];return;}
    if(self.scoped)[self.cloud stopAccessingSecurityScopedResource];
    self.cloud=url;self.scoped=[url startAccessingSecurityScopedResource];[self syncNow:nil];
}
- (NSData *)readSmall:(NSURL *)url limit:(NSUInteger)limit error:(NSError **)error {
    int fd=open(url.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return nil;
    struct stat st;
    if(fstat(fd,&st)!=0 || !S_ISREG(st.st_mode) || st.st_size<0 || (uint64_t)st.st_size>limit){close(fd);return nil;}
    NSMutableData *data=[NSMutableData dataWithLength:limit+1];
    ssize_t count=read(fd,data.mutableBytes,limit+1);close(fd);
    if(count<0 || (NSUInteger)count>limit)return nil;
    data.length=(NSUInteger)count;return data;
}
- (BOOL)replace:(NSData *)data at:(NSURL *)url error:(NSError **)error {
    NSData *old=[self readSmall:url limit:4096 error:nil];
    if([data isEqualToData:old])return YES;
    return [data writeToURL:url options:NSDataWritingAtomic error:error];
}
- (void)syncNow:(id)sender {
    if(!self.cloud)return;
    NSError *error=nil;
    NSURL *local=[NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/MacSleepControl"] isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:local withIntermediateDirectories:YES attributes:nil error:&error];
    NSURL *online=[self.cloud URLByAppendingPathComponent:@"online.txt"];
    if(![[NSFileManager defaultManager] fileExistsAtPath:online.path])
        [self replace:[@"尚未收到本次查询回复。" dataUsingEncoding:NSUTF8StringEncoding] at:online error:nil];
    NSURL *ping=[self.cloud URLByAppendingPathComponent:@"ping.txt"];
    NSData *pingData=[self readSmall:ping limit:256 error:nil];
    NSString *pingText=[[NSString alloc] initWithData:pingData encoding:NSUTF8StringEncoding];
    NSRegularExpression *pingPattern=[NSRegularExpression regularExpressionWithPattern:@"\\A[0-9]{9}\\|[0-9T:+Z-]{20,25}\\s*\\z" options:0 error:nil];
    if(pingText && [pingPattern numberOfMatchesInString:pingText options:0 range:NSMakeRange(0,pingText.length)]==1){
        NSArray *parts=[[pingText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByString:@"|"];
        NSDate *issued=[[NSISO8601DateFormatter new] dateFromString:parts[1]];
        NSTimeInterval age=issued ? -issued.timeIntervalSinceNow : 9999;
        NSString *previous=[[NSUserDefaults standardUserDefaults] stringForKey:@"LastOnlineChallenge"];
        if(age>=-30 && age<=120 && ![previous isEqualToString:pingText]){
            NSString *answer=[NSString stringWithFormat:@"Mac 已回应本次查询。\n请求码：%@\n回应时间：%@\n这表示回应时 Mac 接收程序正在运行；不保证屏幕已亮或远程桌面可用。",parts[0],[[NSISO8601DateFormatter new] stringFromDate:NSDate.date]];
            if([self replace:[answer dataUsingEncoding:NSUTF8StringEncoding] at:[self.cloud URLByAppendingPathComponent:@"online.txt"] error:&error]){
                [[NSUserDefaults standardUserDefaults] setObject:pingText forKey:@"LastOnlineChallenge"];
                NSString *when=[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
                [self.onlineRow show:SetupReady detail:[@"最近回应手机查询：" stringByAppendingString:when]];
            }
        }
    }
    NSURL *request=[self.cloud URLByAppendingPathComponent:@"request.txt"];
    if([[NSFileManager defaultManager] fileExistsAtPath:request.path]){
        NSData *data=[self readSmall:request limit:256 error:&error];
        if(!data){[self showError:error];return;}
        NSString *text=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSRegularExpression *regex=[NSRegularExpression regularExpressionWithPattern:@"\\A(?:(20|30|50|60|120|180|240|300)\\|[0-9]{9}|sleep\\|[0-9]{9}\\|[0-9T:+Z-]{20,25})\\s*\\z" options:0 error:nil];
        if(text && [regex numberOfMatchesInString:text options:0 range:NSMakeRange(0,text.length)]==1){
            if(![self replace:data at:[local URLByAppendingPathComponent:@"request.txt"] error:&error]){[self showError:error];return;}
        }
    }
    NSURL *status=[NSURL fileURLWithPath:@"/var/db/io.github.esp32macremote.sleep/status.txt"];
    if([[NSFileManager defaultManager] fileExistsAtPath:status.path]){
        NSData *data=[self readSmall:status limit:4096 error:&error];
        if(!data || ![self replace:data at:[self.cloud URLByAppendingPathComponent:@"status.txt"] error:&error]){[self showError:error];return;}
        NSString *text=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        // Any new answer settles the request, including a failure or a value sent from the phone.
        if(![text isEqualToString:self.receipt?:@""])self.pendingMinutes=0;
        self.receipt=text;
        [self showReceipt:[text componentsSeparatedByString:@"\n"]];
    } else [self.receiverRow show:SetupWaiting detail:@"还没有执行回执。如果已经发送过请求，请按教程安装系统接收器。"];
    NSString *checked=[NSDateFormatter localizedStringFromDate:NSDate.date dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
    [self.folderRow show:SetupReady detail:[NSString stringWithFormat:@"已连接，每 5 秒同步一次。最近检查：%@",checked]];
    if(self.pendingMinutes && -self.pendingSince.timeIntervalSinceNow>90){
        [self.receiverRow show:SetupNeedsAttention detail:[NSString stringWithFormat:@"闲置 %ld 分钟的请求没有收到回应。请按教程检查系统接收器是否已安装。",(long)self.pendingMinutes]];
        [self summarize:@"睡眠接收器没有回应" symbol:@"exclamationmark.triangle"];
        return;
    }
    NSString *summary=self.pendingMinutes?[NSString stringWithFormat:@"已提交闲置 %ld 分钟，约 30 秒内生效",(long)self.pendingMinutes]:self.idleMinutes?[NSString stringWithFormat:@"已连接 · 闲置 %ld 分钟后睡眠",(long)self.idleMinutes]:@"已连接";
    [self summarize:summary symbol:@"moon.zzz"];
}
- (void)showReceipt:(NSArray<NSString *> *)lines {
    NSString *result=lines.firstObject.length?lines.firstObject:@"回执已同步。";
    NSRegularExpression *pattern=[NSRegularExpression regularExpressionWithPattern:@"闲置 ([0-9]+) 分钟后自动睡眠" options:0 error:nil];
    NSTextCheckingResult *match=[pattern firstMatchInString:result options:0 range:NSMakeRange(0,result.length)];
    if(match)self.idleMinutes=[result substringWithRange:[match rangeAtIndex:1]].integerValue;
    NSString *when=@"";
    for(NSString *line in lines)if([line hasPrefix:@"执行时间："])when=[@"\n" stringByAppendingString:line];
    BOOL failed=[result containsString:@"失败"]||[result containsString:@"过期"];
    [self.receiverRow show:failed?SetupNeedsAttention:SetupReady detail:[result stringByAppendingString:when]];
}
- (void)showError:(NSError *)error {
    [self.folderRow show:SetupNeedsAttention detail:[NSString stringWithFormat:@"同步失败：%@ 请重新选择文件夹。",error.localizedDescription?:@"无法读取文件。"]];
    [self summarize:@"同步失败，请打开设置检查" symbol:@"exclamationmark.triangle"];
}
- (void)applicationWillTerminate:(NSNotification *)note { if(self.scoped)[self.cloud stopAccessingSecurityScopedResource]; }
@end
int main(int argc,const char *argv[]){ @autoreleasepool {NSApplication *app=NSApplication.sharedApplication;SleepSyncDelegate *delegate=[SleepSyncDelegate new];app.delegate=delegate;[app run];}return 0; }
