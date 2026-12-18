module shellquote

import bytes
import strings
import unicode.utf8

// Join quotes each argument and joins them with a space.
// If passed to /bin/sh, the resulting string will be split back into the
// original arguments.
export function join(args: [string]...) -> string {
    let buf: bytes::Buffer = bytes::Buffer {}
    for (i, arg) in args {
        if i != 0 {
            buf.write_byte(' ')
        }
        quote(arg, &buf)
    }
    return buf.string()
}

const SPECIAL_CHARS = "\\'\"`${[|&;<>()*?!"
const EXTRA_SPECIAL_CHARS = " \t\n"
const PREFIX_CHARS = "~"

function quote(mutable word: string, buf: &bytes::Buffer) {
    let mutable in_quote = false
    let orig_len = buf.len()
    if word.length() == 0 {
        buf.write_string("''")
        return
    }
    let (mutable cur, mutable prev) = (word, word)
    let mutable at_start = true
    while cur.length() > 0 {
        let (c, l) = utf8::decode_rune_in_string(cur)
        cur = cur[l..]
        if strings::contains_rune(SPECIAL_CHARS, c) or (at_start and strings::contains_rune(PREFIX_CHARS, c)) {
            if cur.length() < prev.length() {
                buf.write_string(prev[0..<prev.length() - cur.length() - l])
            }
            buf.write_byte('\\')
            buf.write_rune(c)
            prev = cur
        } else if strings::contains_rune(EXTRA_SPECIAL_CHARS, c) {
            buf.truncate(orig_len)
            jump 'quote
        }
        at_start = false
    }
    if prev.length() > 0 {
        buf.write_string(prev)
    }
    return
    label 'quote:
    while word.length() > 0 {
        let i = strings::index_rune(word, '\'')
        if i == -1 {
            break
        }
        if i > 0 {
            if not in_quote {
                buf.write_byte('\'')
                in_quote = true
            }
            buf.write_string(word[0..<i])
        }
        word = word[i + 1..]
        if in_quote {
            buf.write_byte('\'')
            in_quote = false
        }
        buf.write_string("\\'")
    }
    if word.length() > 0 {
        if not in_quote {
            buf.write_byte('\'')
        }
        buf.write_string(word)
        buf.write_byte('\'')
    }
}
