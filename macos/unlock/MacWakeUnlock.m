#import <Cocoa/Cocoa.h>
#import <Security/Security.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <sys/file.h>
#import <unistd.h>
#import "LocalUnlock.h"
#import "../common/SetupWindow.h"

static NSString *Service=@"io.github.esp32macremote.unlock.password";
static NSString *Base(void){return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/ESP32MacRemoteUnlock"];}
static NSString *Now(void){return [[NSISO8601DateFormatter new]stringFromDate:NSDate.date];}
static NSData *ReadSmall(NSString *path,NSUInteger max){
 int fd=open(path.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);if(fd<0)return nil;
 struct stat st;if(fstat(fd,&st)||!S_ISREG(st.st_mode)||st.st_size<0||st.st_size>max){close(fd);return nil;}
 NSMutableData *data=[NSMutableData dataWithLength:max+1];ssize_t n=read(fd,data.mutableBytes,max+1);close(fd);if(n<0||n>max)return nil;data.length=n;return data;
}
static BOOL Equal(NSString*a,NSString*b){NSData*x=[a dataUsingEncoding:NSUTF8StringEncoding],*y=[b dataUsingEncoding:NSUTF8StringEncoding];if(!x||x.length!=y.length||x.length<32)return NO;const uint8_t*p=x.bytes,*q=y.bytes;uint8_t d=0;for(NSUInteger i=0;i<x.length;i++)d|=p[i]^q[i];return d==0;}
static NSMutableDictionary *KC(void){return [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,(__bridge id)kSecAttrService:Service,(__bridge id)kSecAttrAccount:NSUserName()} mutableCopy];}
static void NonInteractive(NSMutableDictionary*q){
 // Fail instead of showing a hidden authorization dialog during a locked request.
 LAContext*ctx=[LAContext new];ctx.interactionNotAllowed=YES;q[(__bridge id)kSecUseAuthenticationContext]=ctx;
 q[(__bridge id)kSecUseAuthenticationUI]=(__bridge id)kSecUseAuthenticationUIFail;
}
static NSData *Password(BOOL interactive){NSMutableDictionary*q=KC();q[(__bridge id)kSecReturnData]=@YES;if(!interactive)NonInteractive(q);CFTypeRef result=NULL;OSStatus rc=SecItemCopyMatching((__bridge CFDictionaryRef)q,&result);return rc==errSecSuccess?CFBridgingRelease(result):nil;}
static BOOL PasswordPresent(void){NSMutableDictionary*q=KC();q[(__bridge id)kSecReturnAttributes]=@YES;NonInteractive(q);CFTypeRef result=NULL;OSStatus rc=SecItemCopyMatching((__bridge CFDictionaryRef)q,&result);if(result)CFRelease(result);return rc==errSecSuccess;}
static OSStatus SavePassword(NSData*d){NSMutableDictionary*q=KC();OSStatus rc=SecItemUpdate((__bridge CFDictionaryRef)q,(__bridge CFDictionaryRef)@{(__bridge id)kSecValueData:d});if(rc==errSecItemNotFound){q[(__bridge id)kSecValueData]=d;q[(__bridge id)kSecAttrAccessible]=(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;rc=SecItemAdd((__bridge CFDictionaryRef)q,NULL);}return rc;}
static BOOL ValidPassword(NSString*p){if(!p.length||p.length>64)return NO;for(NSUInteger i=0;i<p.length;i++){unichar c=[p characterAtIndex:i];if(c<32||c>126)return NO;}return YES;}
static void Trace(NSString*phase){NSString*p=[Base() stringByAppendingPathComponent:@"local-unlock-state.log"];NSString*old=[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil]?:@"";if(old.length>12000)old=[old substringFromIndex:old.length-12000];[[old stringByAppendingFormat:@"%@ %@\n",Now(),phase]writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];chmod(p.fileSystemRepresentation,0600);}
static void WriteJSON(NSString*name,NSDictionary*d){NSString*p=[Base()stringByAppendingPathComponent:name];[[NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:nil]writeToFile:p atomically:YES];chmod(p.fileSystemRepresentation,0600);}

@interface UnlockApp:NSObject<NSApplicationDelegate>
@property NSWindow*window;@property NSTextField*status;@property NSSecureTextField*password;@property NSSecureTextField*confirm;@property NSButton*sso;
@property SetupRow*accessRow;@property SetupRow*folderRow;@property SetupRow*passwordRow;@property SetupRow*enabledRow;@property NSButton*removeButton;@property NSButton*toggleButton;@property NSMenuItem*summaryItem;@property NSMenuItem*pauseItem;
@property NSStatusItem*item;@property NSString*requestToken;@property NSURL*cloud;@property BOOL scoped;@property BOOL busy;@property (atomic) BOOL cancelled;@property (atomic) BOOL sleeping;@property double deadline;@property NSDate*issued;
@end
@implementation UnlockApp
- (void)applicationDidFinishLaunching:(NSNotification*)n{
 [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
 NSArray*args=NSProcessInfo.processInfo.arguments;
 if([args containsObject:@"--diagnostic"]){NSMutableDictionary*d=[LULocalDiagnostic(YES) mutableCopy];d[@"timestamp"]=Now();d[@"run_id"]=NSUUID.UUID.UUIDString;d[@"mode"]=@"read_only_no_credentials_no_input";WriteJSON(@"local-diagnostic.json",d);[NSApp terminate:nil];return;}
 NSData*d=ReadSmall([Base()stringByAppendingPathComponent:@"config.json"],2048);NSDictionary*c=d?[NSJSONSerialization JSONObjectWithData:d options:0 error:nil]:nil;self.requestToken=[c isKindOfClass:NSDictionary.class]&&[c[@"request_token"] isKindOfClass:NSString.class]?c[@"request_token"]:nil;
 [self buildMenu];
 [self build];NSData*b=[NSUserDefaults.standardUserDefaults dataForKey:@"CloudBookmark"];if(b){BOOL stale=NO;NSURL*u=[NSURL URLByResolvingBookmarkData:b options:NSURLBookmarkResolutionWithSecurityScope|NSURLBookmarkResolutionWithoutUI relativeToURL:nil bookmarkDataIsStale:&stale error:nil];if([u.path isEqualToString:[self cloudPath]]){self.cloud=u;self.scoped=[u startAccessingSecurityScopedResource];}}
 [self refresh];
 NSNotificationCenter*nc=NSWorkspace.sharedWorkspace.notificationCenter;
 [nc addObserver:self selector:@selector(willSleep:) name:NSWorkspaceWillSleepNotification object:nil];[nc addObserver:self selector:@selector(didWake:) name:NSWorkspaceDidWakeNotification object:nil];
 [NSUserDefaults.standardUserDefaults setBool:PasswordPresent() forKey:@"KeychainReady"];
 if([args containsObject:@"--enable"])[self enable:nil];
 [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
 [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer*t){NSMutableDictionary*d=[LULocalDiagnostic(YES)mutableCopy];d[@"timestamp"]=Now();d[@"enabled"]=@([NSUserDefaults.standardUserDefaults boolForKey:@"Enabled"]);d[@"busy"]=@(self.busy);d[@"keychain_item_present"]=@([NSUserDefaults.standardUserDefaults boolForKey:@"KeychainReady"]);WriteJSON(@"local-state.json",d);[self refresh];}];
 if(![args containsObject:@"--background"])[self show:nil];Trace(@"helper_started_local_only");
}
- (NSString*)cloudPath{return [NSHomeDirectory()stringByAppendingPathComponent:@"Library/Mobile Documents/iCloud~is~workflow~my~workflows/Documents/MacSleepControl"];}
- (void)buildMenu{
 self.item=[NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
 NSMenu*m=[NSMenu new];m.autoenablesItems=NO;
 self.summaryItem=[m addItemWithTitle:@"" action:NULL keyEquivalent:@""];self.summaryItem.enabled=NO;
 [m addItem:NSMenuItem.separatorItem];
 self.pauseItem=[m addItemWithTitle:@"暂停并取消本次解锁" action:@selector(pause:) keyEquivalent:@""];self.pauseItem.target=self;self.pauseItem.image=SetupSymbol(@"pause.circle",nil);
 NSMenuItem*settings=[m addItemWithTitle:@"设置…" action:@selector(show:) keyEquivalent:@","];settings.target=self;settings.image=SetupSymbol(@"gearshape",nil);
 [m addItem:NSMenuItem.separatorItem];
 NSMenuItem*quit=[m addItemWithTitle:@"停用自动解锁并退出" action:@selector(quit:) keyEquivalent:@"q"];quit.target=self;
 self.item.menu=m;
}
- (void)build{
 NSButton*access=[NSButton buttonWithTitle:@"授权…" target:self action:@selector(permission:)];
 self.accessRow=[SetupRow rowWithTitle:@"辅助功能权限" accessory:access];
 NSButton*folder=[NSButton buttonWithTitle:@"选择文件夹…" target:self action:@selector(connect:)];
 self.folderRow=[SetupRow rowWithTitle:@"iCloud 文件夹" accessory:folder];
 self.removeButton=[NSButton buttonWithTitle:@"删除密码…" target:self action:@selector(confirmRemove:)];
 self.passwordRow=[SetupRow rowWithTitle:@"Mac 登录密码" accessory:self.removeButton];
 self.toggleButton=[NSButton buttonWithTitle:@"启用" target:self action:@selector(toggle:)];
 self.enabledRow=[SetupRow rowWithTitle:@"自动解锁" accessory:self.toggleButton];

 self.password=[[NSSecureTextField alloc]initWithFrame:NSZeroRect];self.password.placeholderString=@"Mac 登录密码";self.password.accessibilityLabel=@"Mac 登录密码";
 self.confirm=[[NSSecureTextField alloc]initWithFrame:NSZeroRect];self.confirm.placeholderString=@"再输入一次";self.confirm.accessibilityLabel=@"再次输入 Mac 登录密码";
 NSButton*save=[NSButton buttonWithTitle:@"保存并启用" target:self action:@selector(save:)];
 NSStackView*entry=[NSStackView stackViewWithViews:@[self.password,self.confirm,save]];
 entry.distribution=NSStackViewDistributionFill;entry.edgeInsets=NSEdgeInsetsMake(10,48,12,14);
 [self.password.widthAnchor constraintEqualToAnchor:self.confirm.widthAnchor].active=YES;

 self.sso=[NSButton checkboxWithTitle:@"兼容新版系统密码界面（仅限本人的 Mac 登录密码）" target:self action:@selector(ssoChanged:)];
 self.sso.state=[NSUserDefaults.standardUserDefaults boolForKey:@"AllowPlatformSSO"]?NSControlStateValueOn:NSControlStateValueOff;
 self.status=[NSTextField wrappingLabelWithString:@"密码支持 1–64 个英文、数字及英文半角符号。"];
 self.status.textColor=NSColor.secondaryLabelColor;
 NSButton*check=[NSButton buttonWithTitle:@"检查状态" target:self action:@selector(check:)];check.toolTip=@"只读取状态，不读取也不输入密码";
 NSButton*done=[NSButton buttonWithTitle:@"完成" target:self action:@selector(hide:)];
 self.window=SetupWindow(@"Mac 唤醒并解锁",560,@[
  SetupHeading(@"lock.open.fill",@"唤醒后在本机解锁",@"ESP32 只负责蓝牙唤醒。密码只保存在这台 Mac 的钥匙串，确认处于锁屏后才输入。"),
  SetupGroup(@[self.accessRow,self.folderRow,self.passwordRow,entry,self.enabledRow]),
  self.sso,self.status,SetupFooter(@[check],done)]);
}
/// Redraws every row, the menu and the menu bar icon from the current state. Reads no password.
- (void)refresh{
 NSUserDefaults*u=NSUserDefaults.standardUserDefaults;
 BOOL access=AXIsProcessTrusted()&&CGPreflightPostEventAccess(),folder=self.cloud&&self.requestToken.length>=32,saved=[u boolForKey:@"KeychainReady"],enabled=[u boolForKey:@"Enabled"];
 [self.accessRow show:access?SetupReady:SetupNeedsAttention detail:access?@"已授权":@"在系统设置中允许“Mac Wake Unlock”，才能在锁屏界面输入密码。"];
 [self.folderRow show:folder?SetupReady:SetupNeedsAttention detail:folder?@"已连接":self.cloud?@"缺少请求令牌。请用 install.py --config 重新安装。":@"请选择 iCloud 云盘 → Shortcuts → MacSleepControl。"];
 [self.passwordRow show:saved?SetupReady:SetupNeedsAttention detail:saved?@"已保存在本机钥匙串。需要更换时在下方重新填写。":@"没有可用的密码。以前保存过可直接点“启用”并允许钥匙串访问，否则在下方填写两遍。"];
 BOOL working=enabled&&access&&folder&&saved;
 [self.enabledRow show:working?SetupReady:enabled?SetupNeedsAttention:SetupWaiting detail:working?@"等待手机的一次性请求。出错时只尝试一次。":enabled?@"已启用，但上面还有未完成的项目，暂时不能解锁。":@"已停用，不会输入密码。"];
 self.toggleButton.title=enabled?@"暂停":@"启用";self.toggleButton.enabled=enabled||(access&&folder);
 self.pauseItem.enabled=enabled;
 NSString*text=working?@"自动解锁已启用":enabled?@"需要完成设置":@"自动解锁已停用";
 self.summaryItem.title=text;
 NSImage*image=SetupSymbol(working?@"lock.open":enabled?@"exclamationmark.triangle":@"lock.slash",text);image.template=YES;
 self.item.button.image=image;self.item.button.toolTip=[@"Mac 唤醒并解锁：" stringByAppendingString:text];
}
- (void)toggle:(id)x{if([NSUserDefaults.standardUserDefaults boolForKey:@"Enabled"])[self pause:nil];else [self enable:nil];}
- (void)confirmRemove:(id)x{
 NSAlert*a=[NSAlert new];a.alertStyle=NSAlertStyleWarning;a.messageText=@"删除保存在本机的密码？";a.informativeText=@"自动解锁会同时停用。以后要使用时需要重新填写密码。";
 NSButton*remove=[a addButtonWithTitle:@"删除"];remove.hasDestructiveAction=YES;remove.keyEquivalent=@"";
 NSButton*cancel=[a addButtonWithTitle:@"取消"];cancel.keyEquivalent=@"\r";
 [a beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r){if(r==NSAlertFirstButtonReturn){[self remove:nil];[self refresh];}}];
}
- (void)show:(id)x{[self refresh];[NSApp activateIgnoringOtherApps:YES];[self.window makeKeyAndOrderFront:nil];}
- (void)hide:(id)x{[self.window orderOut:nil];}
- (void)pause:(id)x{self.cancelled=YES;[NSUserDefaults.standardUserDefaults setBool:NO forKey:@"Enabled"];self.status.stringValue=@"已暂停；不会继续输入密码。";Trace(@"paused");}
- (void)quit:(id)x{[self pause:nil];[NSApp terminate:nil];}
- (void)willSleep:(NSNotification*)n{self.sleeping=YES;self.cancelled=YES;Trace(@"system_will_sleep_attempt_cancelled");}
- (void)didWake:(NSNotification*)n{self.sleeping=NO;Trace(@"system_did_wake");}
- (void)ssoChanged:(id)x{[NSUserDefaults.standardUserDefaults setBool:self.sso.state==NSControlStateValueOn forKey:@"AllowPlatformSSO"];self.cancelled=YES;}
- (void)permission:(id)x{AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt:@YES});CGRequestPostEventAccess();self.status.stringValue=@"请在系统设置中允许“Mac 唤醒并解锁”的辅助功能权限，然后回到这里点击“启用”。";}
- (void)enable:(id)x{
 if(!AXIsProcessTrusted()||!CGPreflightPostEventAccess()){self.status.stringValue=@"尚未取得辅助功能／输入控制权限。请先在系统设置授权这个助手。";return;}
 if(!self.cloud||self.requestToken.length<32){self.status.stringValue=@"请先连接专用 iCloud 文件夹。";return;}
 NSData*stored=Password(YES);BOOL ready=stored.length>0;stored=nil;[NSUserDefaults.standardUserDefaults setBool:ready forKey:@"KeychainReady"];if(!ready){self.status.stringValue=@"新版暂时无法读取本机钥匙串密码，请在上方填写两遍并保存。";return;}
 [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"Enabled"];self.status.stringValue=@"已启用。密码仅在本机使用，等待手机的一次性请求。\n请在电脑旁完成真实锁屏和睡眠唤醒测试。";Trace(@"enabled");
}
- (void)remove:(id)x{[self pause:nil];SecItemDelete((__bridge CFDictionaryRef)KC());self.password.stringValue=@"";self.confirm.stringValue=@"";[NSUserDefaults.standardUserDefaults setBool:NO forKey:@"KeychainReady"];self.status.stringValue=@"已删除本机保存的密码并停用。";}
- (void)save:(id)x{NSString*p=self.password.stringValue;if(!ValidPassword(p)||![p isEqualToString:self.confirm.stringValue]){self.status.stringValue=@"请填写两次一致的密码，支持 1–64 个英文、数字及英文半角符号。";return;}OSStatus rc=SavePassword([p dataUsingEncoding:NSUTF8StringEncoding]);self.password.stringValue=@"";self.confirm.stringValue=@"";if(rc!=errSecSuccess){self.status.stringValue=@"本机钥匙串保存失败，未启用。";return;}[NSUserDefaults.standardUserDefaults setBool:YES forKey:@"KeychainReady"];[self enable:nil];}
- (void)connect:(id)x{NSOpenPanel*p=NSOpenPanel.openPanel;p.canChooseDirectories=YES;p.canChooseFiles=NO;p.allowsMultipleSelection=NO;p.directoryURL=[NSURL fileURLWithPath:[self cloudPath]];p.message=@"请选择 iCloud 云盘 → Shortcuts → MacSleepControl。";if([p runModal]!=NSModalResponseOK)return;if(![p.URL.path isEqualToString:[self cloudPath]]){self.status.stringValue=@"请选择 MacSleepControl 专用文件夹。";return;}NSData*b=[p.URL bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope includingResourceValuesForKeys:nil relativeToURL:nil error:nil];if(!b)return;[NSUserDefaults.standardUserDefaults setObject:b forKey:@"CloudBookmark"];if(self.scoped)[self.cloud stopAccessingSecurityScopedResource];self.cloud=p.URL;self.scoped=[self.cloud startAccessingSecurityScopedResource];self.status.stringValue=@"文件夹已连接。已有密码时可直接启用。";[self refresh];}
- (void)check:(id)x{NSMutableDictionary*d=[LULocalDiagnostic(YES)mutableCopy];d[@"timestamp"]=Now();d[@"mode"]=@"read_only_no_credentials_no_input";WriteJSON(@"local-diagnostic.json",d);self.status.stringValue=[NSString stringWithFormat:@"辅助功能：%@；输入权限：%@；保存的密码记录：%@。\n已记录本次状态，没有读取或输入密码。",AXIsProcessTrusted()?@"已授权":@"未授权",CGPreflightPostEventAccess()?@"已授权":@"未授权",PasswordPresent()?@"存在":@"未找到"];}
- (BOOL)allowed{return !self.cancelled&&!self.sleeping&&[NSUserDefaults.standardUserDefaults boolForKey:@"Enabled"]&&NSProcessInfo.processInfo.systemUptime<self.deadline&&self.issued&&-self.issued.timeIntervalSinceNow<=90;}
- (void)receipt:(NSString*)ident message:(NSString*)message{NSString*s=[NSString stringWithFormat:@"请求码：%@\n%@\n时间：%@",ident,message,Now()];[s writeToURL:[self.cloud URLByAppendingPathComponent:@"unlock-result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];dispatch_async(dispatch_get_main_queue(),^{self.status.stringValue=message;});}
- (void)attempt:(NSString*)ident{
 dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{
 __block NSString*why=nil;__block LUUnlockTarget*target=nil;__block BOOL ok=NO;double readyBy=NSProcessInfo.processInfo.systemUptime+5;
 Trace(@"request_accepted_waiting_for_system_target");
 do{dispatch_sync(dispatch_get_main_queue(),^{if(![self allowed]){why=@"本次请求已取消或过期，未输入。";return;}if(LUCurrentLockState()!=LULockStateLocked){why=@"未确认当前用户处于锁屏状态，已停止。";return;}target=LUCaptureTarget([NSUserDefaults.standardUserDefaults boolForKey:@"AllowPlatformSSO"],&why);ok=target&&LULocalGuard(target,self.deadline,^BOOL{return [self allowed];},&why);});if(ok)break;if(![self allowed])break;[NSThread sleepForTimeInterval:0.2];}while(NSProcessInfo.processInfo.systemUptime<readyBy);
 NSData*pd=ok?Password(NO):nil;NSString*pw=pd?[[NSString alloc]initWithData:pd encoding:NSUTF8StringEncoding]:nil;
 if(ok&&!ValidPassword(pw)){ok=NO;why=@"钥匙串密码不可用或字符不支持，未输入。请在 Mac 本地重新保存。";}
 __block NSArray*pairs=nil;
 if(ok)dispatch_sync(dispatch_get_main_queue(),^{if(LULocalGuard(target,self.deadline,^BOOL{return [self allowed];},&why))pairs=LUBuildUnlockEventPairs(pw,64,&why);else ok=NO;});
 pw=nil;pd=nil;if(ok&&!pairs.count)ok=NO;
 if(ok){Trace(@"directed_input_started");for(id pair in pairs){dispatch_sync(dispatch_get_main_queue(),^{ok=LUDeliverEventPair(pair,target,self.deadline,^BOOL{return [self allowed];},&why);});if(!ok)break;[NSThread sleepForTimeInterval:0.012];}}
 pairs=nil;target=nil;
 BOOL confirmed=NO;
 if(ok){Trace(@"password_submitted_waiting_for_unlock");for(int i=0;i<50;i++){__block LULockState state;dispatch_sync(dispatch_get_main_queue(),^{state=LUCurrentLockState();});if(state==LULockStateUnlocked){confirmed=YES;break;}if(self.sleeping)break;[NSThread sleepForTimeInterval:0.2];}why=confirmed?@"Mac 已退出锁屏，本次解锁成功。":@"已提交密码，但未确认解锁成功；不会自动重试。";}
 Trace(confirmed?@"unlock_confirmed":ok?@"unlock_unconfirmed":@"attempt_stopped");
 WriteJSON(@"local-attempt-result.json",@{@"timestamp":Now(),@"request_id":ident,@"submitted":@(ok),@"unlocked_confirmed":@(confirmed),@"message":why?:@"本次解锁停止，未自动重试。"});
 [self receipt:ident message:why?:@"本次解锁停止，未自动重试。"];dispatch_async(dispatch_get_main_queue(),^{self.busy=NO;});
 }});
}
- (void)tick:(id)x{
 if(!self.cloud||self.busy||self.sleeping)return;NSData*d=ReadSmall([[self.cloud URLByAppendingPathComponent:@"unlock-request.txt"]path],1024);NSString*s=d?[[NSString alloc]initWithData:d encoding:NSUTF8StringEncoding]:nil;if(!s)return;
 NSArray*p=[[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]componentsSeparatedByString:@"|"];if(p.count!=3||!Equal(p[2],self.requestToken))return;
 NSString*ident=p[0];if(ident.length!=9||[ident rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789"]invertedSet]].location!=NSNotFound)return;
 NSDate*issued=[[NSISO8601DateFormatter new]dateFromString:p[1]];if(!issued)return;NSString*signature=[NSString stringWithFormat:@"%@|%@",p[0],p[1]];
 NSMutableArray*seen=[[NSUserDefaults.standardUserDefaults arrayForKey:@"Seen"]mutableCopy]?:[NSMutableArray new];if([seen containsObject:signature])return;[seen addObject:signature];while(seen.count>256)[seen removeObjectAtIndex:0];[NSUserDefaults.standardUserDefaults setObject:seen forKey:@"Seen"];[NSUserDefaults.standardUserDefaults synchronize];
 double age=-issued.timeIntervalSinceNow;if(age < -5 || age>90){[self receipt:ident message:@"请求已过期或时间不正确，未输入密码。请重新运行快捷指令。"];return;}
 if(![NSUserDefaults.standardUserDefaults boolForKey:@"Enabled"]){[self receipt:ident message:@"本机助手尚未启用，未输入密码。"];return;}
 double last=[NSUserDefaults.standardUserDefaults doubleForKey:@"LastAttempt"];if(NSDate.date.timeIntervalSince1970-last<60){[self receipt:ident message:@"距离上次尝试不足 60 秒，未重复输入。"];return;}
 [NSUserDefaults.standardUserDefaults setDouble:NSDate.date.timeIntervalSince1970 forKey:@"LastAttempt"];self.busy=YES;self.cancelled=NO;self.issued=issued;self.deadline=NSProcessInfo.processInfo.systemUptime+20;[self attempt:ident];
}
@end
static int Tests(void){@autoreleasepool{NSCAssert(ValidPassword(@"A b9!"),@"supported");NSCAssert(!ValidPassword(@"\n")&&!ValidPassword(@"")&&!ValidPassword(@"中文"),@"unsupported");NSCAssert(Equal(@"0123456789012345678901234567890123",@"0123456789012345678901234567890123"),@"token match");NSCAssert(!Equal(@"0123456789012345678901234567890123",@"0123456789012345678901234567890124"),@"token mismatch");puts("PASS: credential validation and request-token comparison");return 0;}}
int main(int argc,const char*argv[]){@autoreleasepool{if(argc>1&&!strcmp(argv[1],"--self-test"))return Tests();if(argc>1&&!strcmp(argv[1],"--state")){puts([[NSString alloc]initWithData:[NSJSONSerialization dataWithJSONObject:LULocalDiagnostic(YES) options:0 error:nil]encoding:NSUTF8StringEncoding].UTF8String);return 0;}[[NSFileManager defaultManager]createDirectoryAtPath:Base() withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
static int instanceFD=-1;instanceFD=open([[Base()stringByAppendingPathComponent:@"helper.lock"]fileSystemRepresentation],O_CREAT|O_RDWR|O_NOFOLLOW,0600);
if(instanceFD<0||flock(instanceFD,LOCK_EX|LOCK_NB)!=0)return 0;
NSApplication*a=NSApplication.sharedApplication;UnlockApp*d=[UnlockApp new];a.delegate=d;[a run];}return 0;}
