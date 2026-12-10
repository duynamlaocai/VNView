#import "Key84Bridge.h"
#include "Engine.h"

static vKeyHookState *sHookState = nullptr;

static int mapAsciiToMacKey(unichar c) {
    switch (c) {
        case 'a': case 'A': return KEY_A;
        case 'b': case 'B': return KEY_B;
        case 'c': case 'C': return KEY_C;
        case 'd': case 'D': return KEY_D;
        case 'e': case 'E': return KEY_E;
        case 'f': case 'F': return KEY_F;
        case 'g': case 'G': return KEY_G;
        case 'h': case 'H': return KEY_H;
        case 'i': case 'I': return KEY_I;
        case 'j': case 'J': return KEY_J;
        case 'k': case 'K': return KEY_K;
        case 'l': case 'L': return KEY_L;
        case 'm': case 'M': return KEY_M;
        case 'n': case 'N': return KEY_N;
        case 'o': case 'O': return KEY_O;
        case 'p': case 'P': return KEY_P;
        case 'q': case 'Q': return KEY_Q;
        case 'r': case 'R': return KEY_R;
        case 's': case 'S': return KEY_S;
        case 't': case 'T': return KEY_T;
        case 'u': case 'U': return KEY_U;
        case 'v': case 'V': return KEY_V;
        case 'w': case 'W': return KEY_W;
        case 'x': case 'X': return KEY_X;
        case 'y': case 'Y': return KEY_Y;
        case 'z': case 'Z': return KEY_Z;
        case '0': return KEY_0;
        case '1': return KEY_1;
        case '2': return KEY_2;
        case '3': return KEY_3;
        case '4': return KEY_4;
        case '5': return KEY_5;
        case '6': return KEY_6;
        case '7': return KEY_7;
        case '8': return KEY_8;
        case '9': return KEY_9;
        case ' ': return KEY_SPACE;
        case ',': return KEY_COMMA;
        case '.': return KEY_DOT;
        case '/': return KEY_SLASH;
        case ';': return KEY_SEMICOLON;
        case '\'': return KEY_QUOTE;
        case '[': return KEY_LEFT_BRACKET;
        case ']': return KEY_RIGHT_BRACKET;
        case '-': return KEY_MINUS;
        case '=': return KEY_EQUALS;
        case '\\': return KEY_BACK_SLASH;
        case '`': return KEY_BACKQUOTE;
        default: return -1;
    }
}

static unichar mapMacKeyToChar(uint32_t keyCode) {
    bool isCaps = (keyCode & CAPS_MASK) != 0;
    uint16_t kc = (uint16_t)(keyCode & 0xFFFF);
    unichar c = 0;
    switch (kc) {
        case KEY_A: c = 'a'; break; case KEY_B: c = 'b'; break; case KEY_C: c = 'c'; break;
        case KEY_D: c = 'd'; break; case KEY_E: c = 'e'; break; case KEY_F: c = 'f'; break;
        case KEY_G: c = 'g'; break; case KEY_H: c = 'h'; break; case KEY_I: c = 'i'; break;
        case KEY_J: c = 'j'; break; case KEY_K: c = 'k'; break; case KEY_L: c = 'l'; break;
        case KEY_M: c = 'm'; break; case KEY_N: c = 'n'; break; case KEY_O: c = 'o'; break;
        case KEY_P: c = 'p'; break; case KEY_Q: c = 'q'; break; case KEY_R: c = 'r'; break;
        case KEY_S: c = 's'; break; case KEY_T: c = 't'; break; case KEY_U: c = 'u'; break;
        case KEY_V: c = 'v'; break; case KEY_W: c = 'w'; break; case KEY_X: c = 'x'; break;
        case KEY_Y: c = 'y'; break; case KEY_Z: c = 'z'; break;
        case KEY_0: c = '0'; break; case KEY_1: c = '1'; break; case KEY_2: c = '2'; break;
        case KEY_3: c = '3'; break; case KEY_4: c = '4'; break; case KEY_5: c = '5'; break;
        case KEY_6: c = '6'; break; case KEY_7: c = '7'; break; case KEY_8: c = '8'; break;
        case KEY_9: c = '9'; break;
        case KEY_SPACE: c = ' '; break;
        default: break;
    }
    if (isCaps && c >= 'a' && c <= 'z') {
        c = (unichar)(c - 'a' + 'A');
    }
    return c;
}

static NSString *buildOutputString(vKeyHookState *st) {
    if (!st || st->newCharCount == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:st->newCharCount];
    for (int k = (int)st->newCharCount - 1; k >= 0; k--) {
        uint32_t raw = st->charData[k];
        uint32_t cp = 0;
        if ((raw & CHAR_CODE_MASK) || (raw & PURE_CHARACTER_MASK)) {
            cp = getCharacterCode(raw);
        } else {
            cp = (uint32_t)mapMacKeyToChar(raw);
        }
        if (cp > 0) {
            UTF32Char u32 = cp;
            NSString *s = [[NSString alloc] initWithBytes:&u32
                                                   length:sizeof(u32)
                                                 encoding:NSUTF32LittleEndianStringEncoding];
            if (s) [out appendString:s];
        }
    }
    return out;
}

@implementation Key84Bridge

+ (void)initializeEngine {
    if (sHookState == nullptr) {
        sHookState = (vKeyHookState *)vKeyInit();
    } else {
        startNewSession();
    }
    vLanguage = 1;
    vInputType = 0; // Telex
    vCodeTable = 0; // Unicode
    vCheckSpelling = 1;
    vUseModernOrthography = 1;
    vAutoDetectEnglish = 0;
}

+ (void)resetSession {
    if (sHookState == nullptr) {
        sHookState = (vKeyHookState *)vKeyInit();
    } else {
        startNewSession();
    }
}

+ (void)setLanguageVietnamese:(BOOL)vietnamese {
    vLanguage = vietnamese ? 1 : 0;
    [self resetSession];
}

+ (NSDictionary<NSString *, id> *)processChar:(NSString *)ch shift:(BOOL)shift {
    if (sHookState == nullptr) {
        [self initializeEngine];
    }
    if (ch.length == 0) {
        return @{ @"backspaces": @0, @"text": @"" };
    }
    unichar c = [ch characterAtIndex:0];
    int kc = mapAsciiToMacKey(c);
    if (kc < 0) {
        startNewSession();
        return @{ @"backspaces": @0, @"text": ch };
    }
    bool upper = shift || (c >= 'A' && c <= 'Z');
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, (Uint16)kc, upper ? 1 : 0, false);

    if (sHookState->code == vDoNothing || sHookState->code == vBreakWord) {
        return @{ @"backspaces": @0, @"text": ch };
    }
    if (sHookState->code == vWillProcess) {
        NSString *out = buildOutputString(sHookState);
        return @{ @"backspaces": @(sHookState->backspaceCount), @"text": out };
    }
    if (sHookState->code == vRestore || sHookState->code == vRestoreAndStartNewSession) {
        NSMutableString *out = [buildOutputString(sHookState) mutableCopy];
        [out appendString:ch];
        return @{ @"backspaces": @(sHookState->backspaceCount), @"text": out };
    }
    return @{ @"backspaces": @0, @"text": ch };
}

+ (NSDictionary<NSString *, id> *)processBackspace {
    if (sHookState == nullptr) {
        [self initializeEngine];
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, (Uint16)KEY_DELETE, 0, false);
    if (sHookState->code == vWillProcess || sHookState->code == vRestore || sHookState->code == vRestoreAndStartNewSession) {
        NSString *out = buildOutputString(sHookState);
        return @{ @"backspaces": @(sHookState->backspaceCount), @"text": out };
    }
    return @{ @"backspaces": @1, @"text": @"" };
}

+ (NSDictionary<NSString *, id> *)processEnter {
    if (sHookState == nullptr) {
        [self initializeEngine];
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, (Uint16)KEY_RETURN, 0, false);
    if (sHookState->code == vRestore || sHookState->code == vRestoreAndStartNewSession) {
        NSString *out = buildOutputString(sHookState);
        return @{ @"backspaces": @(sHookState->backspaceCount), @"text": out, @"enter": @YES };
    }
    return @{ @"backspaces": @0, @"text": @"", @"enter": @YES };
}

@end
