// What agent-device can't do on macOS, as four small commands:
//   keys press <process ID, or 0 for the whole Mac> <key code> <modifier flags>
//   keys resize <notification name> <width> <height>
//   keys click <process ID> <x> <y> <times>   refuses when another app's window would get it. 0 times only checks
//   keys focus <process ID>             prints the frame of the element that gets the keys
// agent-device sends its clicks as touches, which do nothing on macOS 27.3. Global shortcuts only react to keys for the whole Mac. The app's test hook resizes its window on the notification.
#include <ApplicationServices/ApplicationServices.h>

static void post(pid_t pid, CGKeyCode code, bool down, CGEventFlags flags) {
    CGEventRef event = CGEventCreateKeyboardEvent(NULL, code, down);
    CGEventSetFlags(event, flags);
    if (pid) CGEventPostToPid(pid, event);
    else CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    usleep(10000);
}

static int press(pid_t pid, CGKeyCode code, CGEventFlags flags) {
    const struct { CGEventFlags flag; CGKeyCode code; } modifiers[] = {
        {kCGEventFlagMaskControl, 59}, {kCGEventFlagMaskAlternate, 58}, {kCGEventFlagMaskShift, 56},
        {kCGEventFlagMaskCommand, 55}};
    for (int i = 0; i < 4; i++)
        if (flags & modifiers[i].flag) post(pid, modifiers[i].code, true, flags);
    post(pid, code, true, flags);
    post(pid, code, false, flags);
    for (int i = 3; i >= 0; i--)
        if (flags & modifiers[i].flag) post(pid, modifiers[i].code, false, 0);
    return 0;
}

static int focus(pid_t pid) {
    CFTypeRef element = NULL, value = NULL;
    CGRect frame;
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute, &element);
    if (element) AXUIElementCopyAttributeValue(element, CFSTR("AXFrame"), &value);
    if (value && AXValueGetValue(value, kAXValueTypeCGRect, &frame))
        printf("%f %f %f %f\n", frame.origin.x, frame.origin.y, frame.size.width, frame.size.height);
    return 0;
}

static int resize(const char *name, double width, double height) {
    const void *keys[] = {CFSTR("width"), CFSTR("height")};
    const void *values[] = {CFNumberCreate(NULL, kCFNumberDoubleType, &width),
                            CFNumberCreate(NULL, kCFNumberDoubleType, &height)};
    CFDictionaryRef size = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks,
                                              &kCFTypeDictionaryValueCallBacks);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDistributedCenter(),
                                         CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8), NULL, size, true);
    usleep(500000);
    return 0;
}

// The list begins with the window in front. Finder's windows may get a click, because that is a way to leave the app.
static int check(pid_t app, CGPoint point) {
    CFArrayRef windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    double screen = CGDisplayBounds(CGMainDisplayID()).size.width;
    for (CFIndex i = 0; windows && i < CFArrayGetCount(windows); i++) {
        CFDictionaryRef window = CFArrayGetValueAtIndex(windows, i);
        CGRect frame;
        int owner = 0, layer = 0;
        CGRectMakeWithDictionaryRepresentation(CFDictionaryGetValue(window, kCGWindowBounds), &frame);
        CFNumberGetValue(CFDictionaryGetValue(window, kCGWindowOwnerPID), kCFNumberIntType, &owner);
        CFNumberGetValue(CFDictionaryGetValue(window, kCGWindowLayer), kCFNumberIntType, &layer);
        // The Dock and other parts of the system cover the whole screen with windows that let clicks through.
        if (!CGRectContainsPoint(frame, point) || (layer != 0 && frame.size.width >= screen)) continue;
        CFStringRef name = CFDictionaryGetValue(window, kCGWindowOwnerName);
        char text[200] = "?";
        if (name) CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
        if (owner == app || !strcmp(text, "Finder")) return 0;
        printf("A window of %s, process %d, would get the click.\n", text, owner);
        return 1;
    }
    return 0;
}

static int click(pid_t app, CGPoint point, int times) {
    if (check(app, point)) return 1;
    if (!times) return 0;
    CGEventPost(kCGHIDEventTap, CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, point, kCGMouseButtonLeft));
    usleep(50000);
    for (int i = 0; i < times * 2; i++) {
        CGEventRef event = CGEventCreateMouseEvent(NULL, i % 2 ? kCGEventLeftMouseUp : kCGEventLeftMouseDown, point,
                                                   kCGMouseButtonLeft);
        CGEventSetIntegerValueField(event, kCGMouseEventClickState, i / 2 + 1);
        CGEventPost(kCGHIDEventTap, event);
        usleep(30000);
    }
    return 0;
}

int main(int count, char **words) {
    if (count == 5 && !strcmp(words[1], "press"))
        return press(atoi(words[2]), (CGKeyCode)atoi(words[3]), strtoull(words[4], NULL, 10));
    if (count == 3 && !strcmp(words[1], "focus")) return focus(atoi(words[2]));
    if (count == 5 && !strcmp(words[1], "resize")) return resize(words[2], atof(words[3]), atof(words[4]));
    if (count == 6 && !strcmp(words[1], "click"))
        return click(atoi(words[2]), CGPointMake(atof(words[3]), atof(words[4])), atoi(words[5]));
    return 2;
}
