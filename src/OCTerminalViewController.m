// OCTerminalViewController - run shell commands in the project (see the header).
#import "OCTerminalViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

@interface OCTerminalViewController () <UITextFieldDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UITextField *commandField;
@property (nonatomic, strong) UIButton *runButton;
@property (nonatomic, strong) NSLayoutConstraint *inputRowBottomConstraint;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@property (nonatomic, copy, nullable) NSString *shellID;
@property (nonatomic, assign) NSInteger shownLength;
@property (nonatomic, assign) NSInteger stillPolls;
@property (nonatomic, assign) BOOL running;
@end

@implementation OCTerminalViewController

- (instancetype)initWithSessionID:(NSString *)sessionID {
    if ((self = [super init])) {
        _sessionID = [sessionID copy];
        self.title = @"Terminal";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [OCTheme backgroundBase];

    self.logView = [[UITextView alloc] init];
    self.logView.backgroundColor = [OCTheme surfaceRaised];
    self.logView.layer.borderColor = [OCTheme borderWeak].CGColor;
    self.logView.layer.borderWidth = 1;
    self.logView.layer.cornerRadius = OCThemeRadiusMedium;
    self.logView.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.logView.textColor = [OCTheme textStrong];
    self.logView.editable = NO;
    self.logView.text = @"$ \n";
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.logView];

    UIView *inputRow = [[UIView alloc] init];
    inputRow.backgroundColor = [OCTheme surfaceRaised];
    inputRow.layer.borderColor = [OCTheme borderWeak].CGColor;
    inputRow.layer.borderWidth = 1;
    inputRow.layer.cornerRadius = OCThemeRadiusMedium;
    inputRow.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:inputRow];

    self.commandField = [[UITextField alloc] init];
    self.commandField.placeholder = @"Run a command";
    self.commandField.font = [UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular];
    self.commandField.textColor = [OCTheme textStrong];
    self.commandField.returnKeyType = UIReturnKeyGo;
    self.commandField.delegate = self;
    self.commandField.translatesAutoresizingMaskIntoConstraints = NO;
    [inputRow addSubview:self.commandField];

    self.runButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.runButton setTitle:@"Run" forState:UIControlStateNormal];
    self.runButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [self.runButton setTitleColor:[OCTheme textInteractive] forState:UIControlStateNormal];
    [self.runButton addTarget:self action:@selector(runTapped) forControlEvents:UIControlEventTouchUpInside];
    self.runButton.translatesAutoresizingMaskIntoConstraints = NO;
    [inputRow addSubview:self.runButton];

    [NSLayoutConstraint activateConstraints:@[
        [self.logView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [self.logView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.logView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.logView.bottomAnchor constraintEqualToAnchor:inputRow.topAnchor constant:-12],
        [inputRow.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [inputRow.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [inputRow.heightAnchor constraintEqualToConstant:48],
        [self.commandField.leadingAnchor constraintEqualToAnchor:inputRow.leadingAnchor constant:12],
        [self.commandField.centerYAnchor constraintEqualToAnchor:inputRow.centerYAnchor],
        [self.commandField.trailingAnchor constraintEqualToAnchor:self.runButton.leadingAnchor constant:-8],
        [self.runButton.trailingAnchor constraintEqualToAnchor:inputRow.trailingAnchor constant:-12],
        [self.runButton.centerYAnchor constraintEqualToAnchor:inputRow.centerYAnchor],
    ]];
    self.inputRowBottomConstraint = [inputRow.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12];
    self.inputRowBottomConstraint.active = YES;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillHideNotification object:nil];
}

- (void)dealloc {
    [self.pollTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)keyboardWillChange:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    CGRect endFrame = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect inView = [self.view convertRect:endFrame fromView:nil];
    CGFloat overlap = MAX(0, self.view.bounds.size.height - inView.origin.y);
    NSTimeInterval duration = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    // The input row sits 12 pt above the safe area; the keyboard replaces that margin.
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;
    self.inputRowBottomConstraint.constant = -(overlap > 0 ? overlap - safeBottom + 12 : 12);
    [UIView animateWithDuration:duration animations:^{
        [self.view layoutIfNeeded];
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    (void)textField;
    [self runTapped];
    return YES;
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)appendLog:(NSString *)text {
    self.logView.text = [self.logView.text stringByAppendingString:text];
    NSRange end = NSMakeRange(self.logView.text.length, 0);
    [self.logView scrollRangeToVisible:end];
}

- (void)runTapped {
    NSString *command = [self.commandField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!command.length || self.running) return;
    [self.commandField resignFirstResponder];
    self.commandField.text = @"";
    self.running = YES;
    self.runButton.enabled = NO;
    [self appendLog:[NSString stringWithFormat:@"$ %@\n", command]];
    __weak typeof(self) weakSelf = self;
    [[self client] runShellCommand:command inSession:self.sessionID completion:^(NSDictionary *shell, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error || ![shell[@"id"] isKindOfClass:[NSString class]]) {
            [strongSelf appendLog:[NSString stringWithFormat:@"Could not run that command (%@).\n$ \n", error.localizedDescription ?: @"server not answering"]];
            strongSelf.running = NO;
            strongSelf.runButton.enabled = YES;
            return;
        }
        strongSelf.shellID = shell[@"id"];
        strongSelf.shownLength = 0;
        strongSelf.stillPolls = 0;
        [strongSelf startPolling];
    }];
}

- (void)startPolling {
    [self.pollTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        [weakSelf pollOutput];
    }];
}

- (void)stopPolling {
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    self.running = NO;
    self.runButton.enabled = YES;
    [self appendLog:@"$ \n"];
}

- (void)pollOutput {
    if (!self.shellID) { [self stopPolling]; return; }
    __weak typeof(self) weakSelf = self;
    [[self client] shellOutput:self.shellID completion:^(NSDictionary *output, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        NSString *text = output[@"output"];
        if (![text isKindOfClass:[NSString class]]) text = @"";
        if ((NSInteger)text.length > strongSelf.shownLength) {
            [strongSelf appendLog:[text substringFromIndex:strongSelf.shownLength]];
            strongSelf.shownLength = text.length;
            strongSelf.stillPolls = 0;
        } else {
            // The command is done when the output stops growing.
            // Three still polls in a row means it finished (or is
            // waiting on input it will never get).
            strongSelf.stillPolls++;
            if (strongSelf.stillPolls >= 3) [strongSelf stopPolling];
        }
    }];
}

@end
