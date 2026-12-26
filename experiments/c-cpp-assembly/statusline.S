// The ggccstatus status line in x86-64 assembly, written by hand: a port of src/*.zig for Linux. An experiment.
// GNU assembler, Intel syntax, any x86-64 processor (SSE2). No library: only system calls.
//
// Nothing checks bounds at run time. What keeps the line inside its 4,096 bytes is its greatest size:
//   text from outside: a wrong byte (1 column) becomes 3 bytes, the rest stays as it is, so at most its size + 2 for each column + 3:
//   model 48+64+3, effort 8+16+3, profile 1024+48+3, folder 1024+128+3+3, branch 128+96+3, version 24+32+3     2,661 bytes
//   three bars of 16 cells of 3 bytes in two colours of 23 bytes                                                  282
//   21 other coloured pieces of 23 bytes, and all numbers, gaps and single characters                          < 700
// That is less than 3,700, and a store goes at most 24 bytes past what it adds.
//
// The scanner:  rsi next byte, rdi end, ebp depth, rbx table of the object's keys, xmm1 and xmm2 all '"' and all '\'.
// The renderer: rdi next byte of the line, r12 where the line starts, r13 the seven colours and the reset, r14d the step of
//               shortening, r15 the symbols (UTF-8 or ASCII). The macros change only rdi, r10, r11, xmm0 and the flags.
.intel_syntax noprefix

.set DIM, 0; .set GREEN, 24; .set YELLOW, 48; .set RED, 72; .set BOLD, 96; .set BLUE, 120; .set CYAN, 144; .set RESET, 168
.set FULL, 0; .set EMPTY, 8; .set DASH, 16; .set AHEAD, 24; .set BEHIND, 32; .set ELLIPSIS, 40
.set CTX, 1; .set FIVE, 2; .set WEEK, 4; .set MODEL, 8; .set EFFORT, 16; .set PROFILE, 32; .set CWD, 64; .set BRANCH, 128
.set LINES, 256; .set ELAPSED, 512; .set VERSION, 1024
.set MOST_PATH, 1024
.set UNSAFE, 3

.bss
.balign 64
v_ctx: .skip 8                  // these eight are -1 when missing
v_five: .skip 16                // the percentage and the reset time
v_week: .skip 16
v_added: .skip 8
v_removed: .skip 8
v_duration: .skip 8
.macro text_buffer name, capacity      // size (0 when missing), 1 if it was cut, bytes
\name: .skip 16 + \capacity
.endm
text_buffer v_name, 48
text_buffer v_id, 48
text_buffer v_effort, 8
text_buffer v_version, 24
text_buffer v_cwd, 1024
text_buffer v_workspace, 1024
text_buffer v_branch, 128
v_malformed: .skip 8
v_stack: .skip 8                // where the scanner returns to when the JSON is malformed
v_encoded: .skip 8
.balign 8
v_options:                      // struct options and struct around of system.h
v_lines: .skip 1
v_colour: .skip 1
v_bar: .skip 1
v_padding: .skip 1
v_ascii: .skip 1
v_no_git: .skip 1
v_is_bad: .skip 1
.skip 1
v_segments: .skip 4
.skip 4
v_around:
v_now: .skip 8
v_columns: .skip 4
v_no_colour: .skip 4
v_home: .skip 16                // address and size
v_config: .skip 16
v_outer_branch: .skip 16
v_gap: .skip 8                  // columns between two parts of the line
v_window: .skip 8
v_most: .skip 8
v_room: .skip 8
v_part: .skip 8                 // 1 usage, 2 the rest, 3 both
v_markers: .skip 8              // 1 !json, 2 !flag
v_prefix: .skip 8

.section .rodata
.balign 16
quotes: .fill 16, 1, 0x22
backslashes: .fill 16, 1, 0x5C
sign_bit: .quad 0x8000000000000000, 0
powers: .double 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
infinity: .quad 0x7FF0000000000000
not_a_number: .quad 0x7FF8000000000000
half: .double 0.5
hundred: .double 100
most_count: .double 1e15
most_epoch: .double 1e12

.macro colour_text string             // 24 bytes: the text, and its size in the last one
9: .ascii "\string"
8: .skip 23 - (8b - 9b)
.byte 8b - 9b
.endm
no_colours: .skip 192
colours_16: colour_text "\033[2m"; colour_text "\033[32m"; colour_text "\033[33m"; colour_text "\033[31m"; colour_text "\033[1m"; colour_text "\033[34m"; colour_text "\033[36m"; colour_text "\033[0m"
colours_256: colour_text "\033[38;5;245m"; colour_text "\033[38;5;78m"; colour_text "\033[38;5;179m"; colour_text "\033[38;5;203m"; colour_text "\033[1m"
    colour_text "\033[38;5;75m"; colour_text "\033[38;5;80m"; colour_text "\033[0m"
true_colours: colour_text "\033[38;2;128;128;128m"; colour_text "\033[38;2;87;199;133m"; colour_text "\033[38;2;229;192;123m"; colour_text "\033[38;2;240;113;120m"
    colour_text "\033[1m"; colour_text "\033[38;2;97;175;239m"; colour_text "\033[38;2;86;182;194m"; colour_text "\033[0m"
colour_tables: .quad colours_16, colours_16, colours_256, true_colours, no_colours

.macro symbol_text string            // 8 bytes, likewise
9: .ascii "\string"
8: .skip 7 - (8b - 9b)
.byte 8b - 9b
.endm
symbols: symbol_text "█"; symbol_text "░"; symbol_text "–"; symbol_text "▲+"; symbol_text "▼-"; symbol_text "…"
ascii_symbols: symbol_text "#"; symbol_text "-"; symbol_text "-"; symbol_text "^+"; symbol_text "v-"; symbol_text ".."

// Every character from U+0080 that isn't one column wide: the first and the last one, and 0 or 2 columns or UNSAFE. In order.
.macro range low, high, class
.long \low, \high, \class
.endm
characters:
range 0x0080, 0x009F, UNSAFE; range 0x00AD, 0x00AD, UNSAFE; range 0x0300, 0x034E, 0; range 0x034F, 0x034F, UNSAFE; range 0x0350, 0x036F, 0
range 0x061C, 0x061C, UNSAFE; range 0x1100, 0x115E, 2; range 0x115F, 0x1160, UNSAFE; range 0x180E, 0x180E, UNSAFE; range 0x1AB0, 0x1AFF, 0
range 0x200B, 0x200F, UNSAFE; range 0x2028, 0x202E, UNSAFE; range 0x2060, 0x206F, UNSAFE; range 0x20D0, 0x20FF, 0
range 0x231A, 0x231B, 2; range 0x23E9, 0x23EC, 2; range 0x23F0, 0x23F0, 2; range 0x23F3, 0x23F3, 2; range 0x25FD, 0x25FE, 2; range 0x2614, 0x2615, 2
range 0x2648, 0x2653, 2; range 0x267F, 0x267F, 2; range 0x2693, 0x2693, 2; range 0x26A1, 0x26A1, 2; range 0x26AA, 0x26AB, 2; range 0x26BD, 0x26BE, 2
range 0x26C4, 0x26C5, 2; range 0x26CE, 0x26CE, 2; range 0x26D4, 0x26D4, 2; range 0x26EA, 0x26EA, 2; range 0x26F2, 0x26F3, 2; range 0x26F5, 0x26F5, 2
range 0x26FA, 0x26FA, 2; range 0x26FD, 0x26FD, 2; range 0x2705, 0x2705, 2; range 0x270A, 0x270B, 2; range 0x2728, 0x2728, 2; range 0x274C, 0x274C, 2
range 0x274E, 0x274E, 2; range 0x2753, 0x2755, 2; range 0x2757, 0x2757, 2; range 0x2795, 0x2797, 2; range 0x27B0, 0x27B0, 2; range 0x27BF, 0x27BF, 2
range 0x2B1B, 0x2B1C, 2; range 0x2B50, 0x2B50, 2; range 0x2B55, 0x2B55, 2
range 0x2E80, 0x3163, 2; range 0x3164, 0x3164, UNSAFE; range 0x3165, 0xA4CF, 2; range 0xAC00, 0xD7A3, 2; range 0xF900, 0xFAFF, 2
range 0xFE00, 0xFE0F, 0; range 0xFE30, 0xFE4F, 2; range 0xFEFF, 0xFEFF, UNSAFE; range 0xFF00, 0xFF60, 2; range 0xFFA0, 0xFFA0, UNSAFE
range 0xFFE0, 0xFFE6, 2; range 0xFFF9, 0xFFFB, UNSAFE; range 0x1F300, 0x1FAFF, 2; range 0x20000, 0x3FFFD, 2; range 0xE0000, 0xE007F, UNSAFE
range 0xFFFFFFFF, 0, 0

// The keys of every object that matters: what to do with the value, where it goes, its capacity. 40 bytes each.
.macro key string, action, to=0, capacity=0
.quad \action, \to
.word \capacity
.byte 8f - 9f
9: .ascii "\string"
8: .skip 21 - (8b - 9b)
.endm
.balign 8
root_keys:
    key "cwd", read_string, v_cwd, 1024
    key "version", read_string, v_version, 24
    key "model", on_model
    key "effort", on_effort
    key "workspace", on_workspace
    key "worktree", on_worktree
    key "cost", on_cost
    key "context_window", on_context
    key "rate_limits", on_limits
    .quad 0
model_keys: key "display_name", read_string, v_name, 48; key "id", read_string, v_id, 48; .quad 0
effort_keys: key "level", read_string, v_effort, 8; .quad 0
workspace_keys: key "current_dir", read_string, v_workspace, 1024; .quad 0
worktree_keys: key "branch", read_string, v_branch, 128; .quad 0
cost_keys: key "total_lines_added", read_count, v_added; key "total_lines_removed", read_count, v_removed; key "total_duration_ms", read_count, v_duration; .quad 0
context_keys: key "used_percentage", read_percentage, v_ctx; .quad 0
limits_keys: key "five_hour", on_five; key "seven_day", on_week; .quad 0
five_keys: key "used_percentage", read_percentage, v_five; key "resets_at", read_epoch, v_five + 8; .quad 0
week_keys: key "used_percentage", read_percentage, v_week; key "resets_at", read_epoch, v_week + 8; .quad 0

// ==== the JSON scanner: one pass (src/scan.zig) ================================================================

.text
malformed:                      // from any depth: straight back to the caller of `scan`
    mov rsp, [v_stack]
    mov byte ptr [v_malformed], 1
    ret

// Read the JSON from rsi to rdi into the variables above.
scan:
    mov [v_stack], rsp
    mov rax, -1
    movq xmm0, rax
    punpcklqdq xmm0, xmm0
    movaps [v_ctx], xmm0
    movaps [v_ctx + 16], xmm0
    movaps [v_ctx + 32], xmm0
    movaps [v_ctx + 48], xmm0
    xor eax, eax
    mov [v_name], rax
    mov [v_id], rax
    mov [v_effort], rax
    mov [v_version], rax
    mov [v_cwd], rax
    mov [v_cwd + 8], rax
    mov [v_workspace], rax
    mov [v_workspace + 8], rax
    mov [v_branch], rax
    mov [v_malformed], rax
    movaps xmm1, [quotes]
    movaps xmm2, [backslashes]
    mov rax, rdi                // a byte-order mark
    sub rax, rsi
    cmp rax, 3
    jb 1f
    cmp word ptr [rsi], 0xBBEF
    jne 1f
    cmp byte ptr [rsi + 2], 0xBF
    jne 1f
    add rsi, 3
1:  call skip_space
    cmp eax, '{'
    jne malformed
    xor ebp, ebp
    mov ebx, offset root_keys
    call object
    call skip_space
    test eax, eax
    jns malformed               // something follows the object
    ret

// The next byte that is not a space, in eax and not yet taken; -1 at the end.
skip_space:
    cmp rsi, rdi
    jae 2f
    movzx eax, byte ptr [rsi]
    cmp eax, ' '
    ja 3f
    je 1f
    cmp eax, 13
    je 1f
    cmp eax, 10
    je 1f
    cmp eax, 9
    jne 3f
1:  inc rsi
    jmp skip_space
2:  or eax, -1
3:  ret

// The raw bytes between the quotes: r8, and the size in rcx. A key with escapes never matches one of ours.
raw_string:
    cmp rsi, rdi
    jae malformed
    cmp byte ptr [rsi], '"'
    jne malformed
    inc rsi
    mov r8, rsi
1:  lea rax, [rsi + 16]         // 16 bytes at a time
    cmp rax, rdi
    ja 2f
    movdqu xmm0, [rsi]
    movdqa xmm3, xmm0
    pcmpeqb xmm0, xmm1
    pcmpeqb xmm3, xmm2
    por xmm0, xmm3
    pmovmskb ecx, xmm0
    test ecx, ecx
    jnz 3f
    mov rsi, rax
    jmp 1b
3:  bsf ecx, ecx
    add rsi, rcx
2:  cmp rsi, rdi
    jae malformed
    movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, '"'
    je 4f
    cmp eax, '\\'
    jne 2b
    inc rsi                     // whatever was escaped; past the end is found in the next turn
    jmp 1b
4:  lea rcx, [rsi - 1]
    sub rcx, r8
    ret

// Skip any value. Brackets are only counted: lenient about what is inside, strict about depth and the end.
skip_value:
    call skip_space
    test eax, eax
    js malformed
    cmp eax, '"'
    je raw_string
    cmp eax, '{'
    je 1f
    cmp eax, '['
    je 1f
    mov r8, rsi                 // a number or a word, up to a delimiter
5:  cmp rsi, rdi
    jae 6f
    movzx eax, byte ptr [rsi]
    call is_delimiter
    je 6f
    cmp eax, '"'
    je malformed
    cmp eax, '{'
    je malformed
    cmp eax, '['
    je malformed
    cmp eax, ':'
    je malformed
    inc rsi
    jmp 5b
6:  cmp rsi, r8
    je malformed
    ret
1:  mov edx, ebp                // the depth
2:  cmp rsi, rdi
    jae malformed
    movzx eax, byte ptr [rsi]
    cmp eax, '"'
    je 4f
    inc rsi
    or eax, 0x20                // '[' and '{', and ']' and '}', differ by this bit only
    cmp eax, '{'
    je 3f
    cmp eax, '}'
    jne 2b
    dec edx
    cmp edx, ebp
    jne 2b
    ret
3:  inc edx
    cmp edx, 16
    jbe 2b
    jmp malformed
4:  call raw_string
    jmp 2b

// Is the byte in eax one that can follow a number? ZF is the answer.
is_delimiter:
    cmp eax, ','
    je 1f
    cmp eax, '}'
    je 1f
    cmp eax, ']'
    je 1f
    cmp eax, ' '
    je 1f
    cmp eax, 10
    je 1f
    cmp eax, 13
    je 1f
    cmp eax, 9
1:  ret

// Read an object whose keys are in the table rbx. Anything else is skipped. An action gets rdx, where to, and ecx, the capacity.
object:
    call skip_space
    cmp eax, '{'
    jne skip_value
    cmp ebp, 16
    jae malformed
    inc rsi
    call skip_space
    cmp eax, '}'
    je 9f
    inc ebp
1:  call skip_space
    call raw_string
    call skip_space
    cmp eax, ':'
    jne malformed
    inc rsi
    mov r10, rbx
2:  mov rax, [r10]
    test rax, rax
    jz 7f                       // not one of ours
    cmp cl, [r10 + 18]
    jne 6f
    cmp rcx, 8                  // the same size: compare the ends of the two, which overlap
    jb 4f
    mov r9, [r8]
    cmp r9, [r10 + 19]
    jne 6f
    mov r9, [r8 + rcx - 8]
    cmp r9, [r10 + rcx + 11]
    jne 6f
    cmp rcx, 16
    jbe 5f
    mov r9, [r8 + 8]
    cmp r9, [r10 + 27]
    je 5f
6:  add r10, 40
    jmp 2b
4:  mov r9, rcx                 // the short ones
3:  dec r9
    js 5f
    mov dl, [r8 + r9]
    cmp dl, [r10 + r9 + 19]
    je 3b
    jmp 6b
5:  cmp rcx, 24                 // cl was compared: a longer key can't be ours
    jae 6b
    mov rdx, [r10 + 8]
    movzx ecx, word ptr [r10 + 16]
    push rbx
    call rax
    pop rbx
    jmp 8f
7:  call skip_value
8:  call skip_space
    inc rsi
    cmp eax, ','
    je 1b
    cmp eax, '}'
    jne malformed
    dec ebp
    ret
9:  inc rsi
    ret

// The objects. The last of two equal keys wins, also when it is null, so each clears its variables first.
on_model:
    mov qword ptr [v_name], 0
    mov qword ptr [v_id], 0
    mov ebx, offset model_keys
    jmp object
on_effort:
    mov qword ptr [v_effort], 0
    mov ebx, offset effort_keys
    jmp object
on_workspace:
    mov qword ptr [v_workspace], 0
    mov ebx, offset workspace_keys
    jmp object
on_worktree:
    mov qword ptr [v_branch], 0
    mov ebx, offset worktree_keys
    jmp object
on_cost:
    or rax, -1
    mov [v_added], rax
    mov [v_removed], rax
    mov [v_duration], rax
    mov ebx, offset cost_keys
    jmp object
on_context:
    or qword ptr [v_ctx], -1
    mov ebx, offset context_keys
    jmp object
on_limits:
    or rax, -1
    mov [v_five], rax
    mov [v_five + 8], rax
    mov [v_week], rax
    mov [v_week + 8], rax
    mov ebx, offset limits_keys
    jmp object
on_five:
    or rax, -1
    mov [v_five], rax
    mov [v_five + 8], rax
    mov ebx, offset five_keys
    jmp object
on_week:
    or rax, -1
    mov [v_week], rax
    mov [v_week + 8], rax
    mov ebx, offset week_keys
    jmp object

// A number in xmm0; NaN if the next value is something else, which is skipped.
// Up to 19 digits as a whole number in rax, and a power of ten in r9d.
read_number:
    call skip_space
    xor r10d, r10d
    cmp eax, '-'
    je 1f
    lea ecx, [rax - '0']
    cmp ecx, 9
    jbe 2f
    call skip_value
    movsd xmm0, [not_a_number]
    ret
1:  inc rsi
    inc r10d
2:  xor eax, eax
    xor r8d, r8d                // digits that count
    xor r9d, r9d
    mov r11, rsi
3:  cmp rsi, rdi
    jae 5f
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 5f
    inc rsi
    cmp r8d, 19
    jae 4f
    lea rax, [rax + rax * 4]
    lea rax, [rcx + rax * 2]
    cmp rax, 1
    sbb r8d, -1                 // one more, unless all are 0 so far
    jmp 3b
4:  inc r9d
    jmp 3b
5:  cmp rsi, r11
    je malformed
    cmp rsi, rdi
    jae 30f
    cmp byte ptr [rsi], '.'
    jne 8f
    inc rsi
    mov r11, rsi
6:  cmp rsi, rdi
    jae 7f
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 7f
    inc rsi
    cmp r8d, 19
    jae 6b
    lea rax, [rax + rax * 4]
    lea rax, [rcx + rax * 2]
    cmp rax, 1
    sbb r8d, -1
    dec r9d
    jmp 6b
7:  cmp rsi, r11
    je malformed
8:  cmp rsi, rdi
    jae 30f
    movzx ecx, byte ptr [rsi]
    or ecx, 0x20
    cmp ecx, 'e'
    jne 20f
    inc rsi
    xor r8d, r8d                // the exponent, and its sign
    xor edx, edx
    cmp rsi, rdi
    jae malformed
    movzx ecx, byte ptr [rsi]
    cmp ecx, '+'
    je 9f
    cmp ecx, '-'
    jne 10f
    dec r8d
9:  inc rsi
10: mov r11, rsi
11: cmp rsi, rdi
    jae 12f
    movzx ecx, byte ptr [rsi]
    sub ecx, '0'
    cmp ecx, 9
    ja 12f
    inc rsi
    cmp edx, 100000
    jae 11b
    lea edx, [rdx + rdx * 4]
    lea edx, [rcx + rdx * 2]
    jmp 11b
12: cmp rsi, r11
    je malformed
    xor edx, r8d                // negative if r8d is -1
    sub edx, r8d
    add r9d, edx
20: cmp rsi, rdi
    jae 30f
    mov rcx, rax
    movzx eax, byte ptr [rsi]
    call is_delimiter
    jne malformed
    mov rax, rcx
30: xorps xmm0, xmm0            // rax * 10^r9d, rounded correctly for every number that this program can use
    test rax, rax
    jz 40f
    js 31f
    cvtsi2sd xmm0, rax
    jmp 32f
31: mov ecx, eax                // too large for the signed conversion: halve it, and keep the bit that was lost for the rounding
    and ecx, 1
    shr rax
    or rax, rcx
    cvtsi2sd xmm0, rax
    addsd xmm0, xmm0
32: cmp r9d, 400
    jg 37f
    cmp r9d, -400
    jl 38f
33: cmp r9d, 22
    jle 34f
    mulsd xmm0, [powers + 22 * 8]
    sub r9d, 22
    jmp 33b
34: cmp r9d, -22
    jge 35f
    divsd xmm0, [powers + 22 * 8]
    add r9d, 22
    jmp 34b
35: test r9d, r9d
    js 36f
    mulsd xmm0, [powers + r9 * 8]
    jmp 40f
36: neg r9d
    divsd xmm0, [powers + r9 * 8]
    jmp 40f
37: movsd xmm0, [infinity]
    jmp 40f
38: xorps xmm0, xmm0
40: test r10d, r10d
    jz 41f
    xorps xmm0, [sign_bit]
41: ret

// Numbers as the nearest whole one, stored at rdx, or -1 if there is none that we can use.
read_percentage:
    push rdx
    call read_number
    pop rdx
    xorps xmm3, xmm3
    ucomisd xmm0, xmm3
    jp missing
    jb missing
    ucomisd xmm0, [infinity]
    je missing
    minsd xmm0, [hundred]
    jmp round
read_count:
    push rdx
    call read_number
    pop rdx
    xorps xmm3, xmm3
    ucomisd xmm0, xmm3
    jp missing
    jb missing
    ucomisd xmm0, [most_count]
    ja missing
round:
    addsd xmm0, [half]
    cvttsd2si rax, xmm0
    mov [rdx], rax
    ret
read_epoch:
    push rdx
    call read_number
    pop rdx
    xorps xmm3, xmm3
    ucomisd xmm0, xmm3
    jp missing
    jbe missing
    ucomisd xmm0, [most_epoch]
    jbe round
missing:
    or qword ptr [rdx], -1
    ret

// Decode a string into the text at rdx, whose capacity is ecx, cut between two characters if it doesn't fit.
// The size is stored at the end, so a string that breaks off counts as missing. r8 next byte, r9 end, r10 1 when full.
read_string:
    xor r10d, r10d
    mov [rdx], r10
    mov [rdx + 8], r10
    lea r8, [rdx + 16]
    lea r9, [r8 + rcx]
    call skip_space
    cmp eax, '"'
    jne skip_value
    inc rsi
1:  lea rax, [rsi + 16]         // 16 bytes at a time, while they are plain ASCII and there is room
    cmp rax, rdi
    ja 2f
    lea rcx, [r8 + 16]
    cmp rcx, r9
    ja 2f
    test r10d, r10d
    jnz 2f
    movdqu xmm0, [rsi]
    movdqu [r8], xmm0
    movdqa xmm3, xmm0
    movdqa xmm4, xmm0
    pcmpeqb xmm3, xmm1
    pcmpeqb xmm4, xmm2
    por xmm0, xmm3              // the top bit is set already in what isn't ASCII
    por xmm0, xmm4
    pmovmskb r11d, xmm0
    test r11d, r11d
    jnz 3f
    mov rsi, rax
    mov r8, rcx
    jmp 1b
3:  bsf r11d, r11d
    add rsi, r11
    add r8, r11
2:  cmp rsi, rdi
    jae malformed
    movzx eax, byte ptr [rsi]
    mov r11, rsi
    inc rsi
    mov ecx, 1
    cmp eax, '"'
    je 9f
    cmp eax, '\\'
    je 5f
    cmp eax, 0xC0               // one whole UTF-8 sequence, or a stray byte, which the renderer replaces
    jb 8f
    cmp eax, 0xF8
    jae 8f
    inc ecx
    cmp eax, 0xE0
    jb 4f
    inc ecx
    cmp eax, 0xF0
    jb 4f
    inc ecx
4:  lea rcx, [r11 + rcx]
41: cmp rsi, rcx
    jae 42f
    cmp rsi, rdi
    jae 42f
    movzx eax, byte ptr [rsi]
    and eax, 0xC0
    cmp eax, 0x80
    jne 42f
    inc rsi
    jmp 41b
42: mov rcx, rsi
    sub rcx, r11
    jmp 8f
5:  cmp rsi, rdi
    jae malformed
    movzx eax, byte ptr [rsi]
    inc rsi
    mov r11d, offset v_encoded
    cmp eax, 'u'
    je 7f
    cmp eax, '"'
    je 6f
    cmp eax, '\\'
    je 6f
    cmp eax, '/'
    je 6f
    mov ecx, 8
    cmp eax, 'b'
    je 61f
    mov ecx, 12
    cmp eax, 'f'
    je 61f
    mov ecx, 10
    cmp eax, 'n'
    je 61f
    mov ecx, 13
    cmp eax, 'r'
    je 61f
    mov ecx, 9
    cmp eax, 't'
    jne malformed
61: mov eax, ecx
    mov ecx, 1
6:  mov [r11], al
    jmp 8f
7:  call unicode_escape
    call encode
8:  test r10d, r10d             // add rcx bytes from r11
    jnz 2b
    mov rax, r9
    sub rax, r8
    cmp rax, rcx
    jae 81f
    inc r10d
    jmp 2b
81: mov al, [r11]
    mov [r8], al
    inc r11
    inc r8
    dec ecx
    jnz 81b
    jmp 2b
9:  mov [rdx + 8], r10
    lea rax, [rdx + 16]
    sub r8, rax
    mov [rdx], r8
    ret

// The character of a \uXXXX, whose "\u" was read, in eax. Joins surrogate pairs; a lone one becomes U+FFFD.
unicode_escape:
    call hex4
    lea ecx, [rax - 0xD800]
    cmp ecx, 0x800
    jae 2f
    cmp ecx, 0x400
    jae 1f
    mov rcx, rdi
    sub rcx, rsi
    cmp rcx, 6
    jb 1f
    cmp word ptr [rsi], 0x755C  // "\u"
    jne 1f
    push rsi
    push rax
    add rsi, 2
    call hex4
    mov ecx, eax
    pop rax
    pop r11
    sub ecx, 0xDC00
    cmp ecx, 0x400
    jae 3f
    sub eax, 0xD800
    shl eax, 10
    lea eax, [rax + rcx + 0x10000]
    jmp 4f
3:  mov rsi, r11
1:  mov eax, 0xFFFD
4:  mov r11d, offset v_encoded
2:  ret

hex4:
    mov rax, rdi
    sub rax, rsi
    cmp rax, 4
    jb malformed
    xor eax, eax
    mov r11d, 4
1:  movzx ecx, byte ptr [rsi]
    inc rsi
    sub ecx, '0'
    cmp ecx, 9
    jbe 2f
    or ecx, 0x20                // 'A' - '0' is 0x11 and 'a' - '0' is 0x31
    sub ecx, 0x31
    cmp ecx, 5
    ja malformed
    add ecx, 10
2:  shl eax, 4
    add eax, ecx
    dec r11d
    jnz 1b
    mov r11d, offset v_encoded
    ret

// The character eax as UTF-8 at r11; the size in ecx.
encode:
    mov ecx, eax
    cmp eax, 0x80
    jae 1f
    mov [r11], al
    mov ecx, 1
    ret
1:  and ecx, 0x3F
    or ecx, 0x80
    cmp eax, 0x800
    jae 2f
    shr eax, 6
    or eax, 0xC0
    mov [r11], al
    mov [r11 + 1], cl
    mov ecx, 2
    ret
2:  push rdx
    mov edx, eax
    shr edx, 6
    and edx, 0x3F
    or edx, 0x80
    cmp eax, 0x10000
    jae 3f
    shr eax, 12
    or eax, 0xE0
    mov [r11], al
    mov [r11 + 1], dl
    mov [r11 + 2], cl
    mov ecx, 3
    pop rdx
    ret
3:  mov [r11 + 3], cl
    mov [r11 + 2], dl
    mov ecx, eax
    shr ecx, 12
    and ecx, 0x3F
    or ecx, 0x80
    mov [r11 + 1], cl
    shr eax, 18
    or eax, 0xF0
    mov [r11], al
    mov ecx, 4
    pop rdx
    ret

// ==== the renderer (src/render.zig) ============================================================================

.macro STYLE which              // start a colour, or stop with RESET: all 24 bytes are copied, and rdi goes on by the size
    movups xmm0, [r13 + \which]
    mov r10, [r13 + \which + 16]
    movups [rdi], xmm0
    mov [rdi + 16], r10
    shr r10, 56
    add rdi, r10
.endm
.macro SYMBOL which
    mov r10, [r15 + \which]
    mov [rdi], r10
    shr r10, 56
    add rdi, r10
.endm
.macro PUT character
    mov byte ptr [rdi], \character
    inc rdi
.endm
.macro SEPARATE                 // from the part before, if there is one: every part puts at least one byte
    cmp rdi, r12
    je 99f
    mov word ptr [rdi], 0x2020
    add rdi, [v_gap]
99:
.endm
.macro HAS segment, otherwise
    test dword ptr [v_segments], \segment
    jz \otherwise
.endm

// Start the colour whose offset is in r11.
style_r11:
    add r11, r13
    movups xmm0, [r11]
    mov r10, [r11 + 16]
    movups [rdi], xmm0
    mov [rdi + 16], r10
    shr r10, 56
    add rdi, r10
    ret

// The number in rax. Changes rax, rcx, rdx.
put_number:
    cmp rax, 10
    jae 1f
    add al, '0'
    mov [rdi], al
    inc rdi
    ret
1:  cmp rax, 100
    jae 2f
    imul ecx, eax, 205          // ecx = eax / 10
    shr ecx, 11
    lea edx, [rcx + rcx * 4]
    add edx, edx
    sub eax, edx
    shl eax, 8
    lea eax, [rax + rcx + 0x3030]
    mov [rdi], ax
    add rdi, 2
    ret
2:  lea r11, [rsp - 8]          // from the last digit back, below the stack pointer, where no signal handler writes
    mov r10, r11
    mov rcx, 0xCCCCCCCCCCCCCCCD
3:  mov r9, rax
    mul rcx
    shr rdx, 3                  // rdx = rax / 10
    lea rax, [rdx + rdx * 4]
    add rax, rax
    sub r9, rax
    add r9d, '0'
    dec r11
    mov [r11], r9b
    mov rax, rdx
    test rdx, rdx
    jnz 3b
4:  mov al, [r11]
    mov [rdi], al
    inc r11
    inc rdi
    cmp r11, r10
    jne 4b
    ret

// The next character from r9, which ends at rcx, in eax. A wrong or cut sequence gives U+FFFD and takes one byte.
decode:
    movzx eax, byte ptr [r9]
    inc r9
    cmp eax, 0x80
    jb 9f
    cmp eax, 0xC2
    jb 8f
    cmp eax, 0xF5
    jae 8f
    cmp r9, rcx
    jae 8f
    movzx r10d, byte ptr [r9]
    xor r10d, 0x80
    cmp r10d, 0x3F
    ja 8f
    cmp eax, 0xE0
    jae 3f
    and eax, 0x1F
    shl eax, 6
    or eax, r10d
    inc r9
    ret
3:  lea r11, [r9 + 1]
    cmp r11, rcx
    jae 8f
    movzx r11d, byte ptr [r11]
    xor r11d, 0x80
    cmp r11d, 0x3F
    ja 8f
    shl r10d, 6
    or r10d, r11d
    cmp eax, 0xF0
    jae 4f
    and eax, 0x0F
    shl eax, 12
    or eax, r10d
    cmp eax, 0x800
    jb 8f
    lea r10d, [rax - 0xD800]
    cmp r10d, 0x800
    jb 8f
    add r9, 2
    ret
4:  lea r11, [r9 + 2]
    cmp r11, rcx
    jae 8f
    movzx r11d, byte ptr [r11]
    xor r11d, 0x80
    cmp r11d, 0x3F
    ja 8f
    shl r10d, 6
    or r10d, r11d
    and eax, 0x07
    shl eax, 18
    or eax, r10d
    lea r10d, [rax - 0x10000]
    cmp r10d, 0x100000
    jae 8f
    add r9, 3
    ret
8:  mov eax, 0xFFFD
9:  ret

// The columns of the character eax, from U+0080, in r10d, or UNSAFE.
classify:
    mov r10d, 1
    lea r11d, [rax - 0x2500]    // lines and blocks, of which the bars are made
    cmp r11d, 0xFC
    jbe 3f
    mov r11d, offset characters
1:  cmp eax, [r11]
    jb 3f
    cmp eax, [r11 + 4]
    jbe 2f
    add r11, 12
    jmp 1b
2:  mov r10d, [r11 + 8]
3:  ret

// The columns of the text from rsi to rcx, in eax, without what is unsafe. r8d is 0 if it is all ASCII. Keeps rsi and rcx.
text_width:
    xor edx, edx
    xor r8d, r8d
    mov r9, rsi
1:  cmp r9, rcx
    jae 3f
    movzx eax, byte ptr [r9]
    cmp eax, 0x80
    jae 2f
    inc r9
    sub eax, 0x20               // 0x20 to 0x7E count
    cmp eax, 0x5F
    adc edx, 0
    jmp 1b
2:  inc r8d
    call decode
    call classify
    cmp r10d, UNSAFE
    je 1b
    add edx, r10d
    jmp 1b
3:  mov eax, edx
    ret

// Put the text from rsi to rcx: safe characters only, at most edx columns, with an ellipsis if it was cut.
// eax and r8d are what text_width said of it.
put_text:
    cmp eax, edx
    ja 5f
    mov r9, rcx
    sub r9, rsi
    test r8d, r8d
    jnz 6f
    cmp eax, r9d
    jne 6f
    cmp eax, 8                  // all of it is plain and fits
    jb 3f
1:  mov r10, [rsi]
    mov [rdi], r10
    add rsi, 8
    add rdi, 8
    sub eax, 8
    cmp eax, 8
    jae 1b
    lea rsi, [rsi + rax - 8]    // the last 8 bytes, over some that are there already
    lea rdi, [rdi + rax - 8]
    mov r10, [rsi]
    mov [rdi], r10
    add rdi, 8
    ret
3:  dec eax
    js 4f
    mov r10b, [rsi]
    mov [rdi], r10b
    inc rsi
    inc rdi
    jmp 3b
4:  ret
5:  movzx r10d, byte ptr [v_ascii]
    sub edx, r10d
    dec edx
    call 6f
    SYMBOL ELLIPSIS
    ret
6:  mov r9, rsi                 // the characters that fit in edx columns
7:  cmp r9, rcx
    jae 9f
    mov rsi, r9
    call decode
    cmp eax, 0x80
    jae 8f
    cmp eax, 0x20
    jb 7b
    cmp eax, 0x7F
    je 7b
    sub edx, 1
    jb 9f
    mov [rdi], al
    inc rdi
    jmp 7b
8:  call classify
    cmp r10d, UNSAFE
    je 7b
    sub edx, r10d
    jb 9f
    cmp eax, 0xFFFD
    je 82f
81: mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    cmp rsi, r9
    jne 81b
    jmp 7b
82: mov dword ptr [rdi], 0xBDBFEF
    add rdi, 3
    jmp 7b
9:  ret

// How many columns of our own output from r12 to rdi fit in edx: eax, and in r9 where that ends. Colours take none.
measure:
    mov r9, r12
    mov rcx, rdi
    xor r8d, r8d
1:  cmp r9, rcx
    jae 9f
    movzx eax, byte ptr [r9]
    cmp eax, 0x80
    jae 3f
    cmp eax, 0x1B
    je 2f
    cmp r8d, edx
    jae 9f
    inc r8d
    inc r9
    jmp 1b
2:  inc r9                      // ours all end in "m"
    cmp byte ptr [r9], 'm'
    jne 2b
    inc r9
    jmp 1b
3:  mov rsi, r9
    call decode
    call classify
    add r10d, r8d
    cmp r10d, edx
    ja 4f
    mov r8d, r10d
    jmp 1b
4:  mov r9, rsi
9:  mov eax, r8d
    ret

// The colour of the percentage rbx, as an offset in r11.
percentage_style:
    mov r11d, GREEN
    cmp rbx, 50
    jl 1f
    mov r11d, YELLOW
    cmp rbx, 80
    jl 1f
    mov r11d, RED
1:  ret

// Label (esi, edx bytes), bar and percentage (rbx, -1 if unknown).
put_gauge:
    SEPARATE
    cmp r14d, 16
    jae 1f
    STYLE DIM
    mov [rdi], esi
    add rdi, rdx
    STYLE RESET
    PUT ' '
1:  movzx ecx, byte ptr [v_bar]
    cmp r14d, 8
    jb 2f
    cmp r14d, 14
    jae 7f
    mov eax, 4
    cmp ecx, eax
    cmova ecx, eax
2:  test ecx, ecx
    jz 7f
    xor eax, eax                // the bar has ecx cells
    test rbx, rbx
    cmovns eax, ebx
    imul eax, ecx
    lea eax, [rax * 8 + 50]
    imul eax, eax, 5243         // / 100, for up to 12,850
    shr eax, 19
    mov edx, eax                // eax full cells, edx eighths of one more
    and edx, 7
    cmp byte ptr [v_ascii], 0
    je 3f
    xor edx, edx
    add eax, 4
3:  shr eax, 3
    cmp eax, ecx
    cmova eax, ecx
    sub ecx, eax                // what is left
    mov r8d, eax
    or r8d, edx
    jz 5f
    call percentage_style
    call style_r11
    test eax, eax
    jz 42f
41: SYMBOL FULL
    dec eax
    jnz 41b
42: test edx, edx
    jz 43f
    dec ecx
    mov eax, 0x90               // U+258F is an eighth, U+2589 is seven
    sub eax, edx
    shl eax, 16
    or eax, 0x96E2
    mov [rdi], eax
    add rdi, 3
43: STYLE RESET
5:  test ecx, ecx
    jz 6f
    STYLE DIM
51: SYMBOL EMPTY
    dec ecx
    jnz 51b
    STYLE RESET
6:  PUT ' '
7:  test rbx, rbx
    js 8f
    call percentage_style
    call style_r11
    mov eax, ebx
    call put_number
    PUT '%'
    STYLE RESET
    ret
8:  STYLE DIM
    SYMBOL DASH
    STYLE RESET
    ret

// The time rax in seconds. Changes rax, rcx, rdx.
put_duration:
    cmp rax, 60
    jae 1f
    mov dword ptr [rdi], 0x6D313C   // "<1m"
    add rdi, 3
    ret
1:  xor edx, edx
    cmp rax, 3600
    jae 2f
    mov ecx, 60
    div ecx
    call put_number
    PUT 'm'
    ret
2:  cmp rax, 86400
    jae 3f
    mov ecx, 3600
    div ecx
    push rdx
    call put_number
    PUT 'h'
    pop rax
    xor edx, edx
    mov ecx, 60
    div ecx
    call put_number
    PUT 'm'
    ret
3:  mov ecx, 86400
    div rcx
    push rdx
    call put_number
    PUT 'd'
    pop rax
    xor edx, edx
    mov ecx, 3600
    div ecx
    call put_number
    PUT 'h'
    ret

// One of the two limits: label esi, percentage rbx, reset time rbp, window v_window.
put_usage:
    test rbx, rbx
    js 9f
    mov edx, 2
    call put_gauge
    test rbp, rbp
    js 9f
    sub rbp, [v_now]
    jle 9f                      // it has passed
    mov rcx, [v_window]
    lea rax, [rcx + 60]
    cmp rbp, rax
    jg 9f
    cmp r14d, 9
    jae 5f
    mov eax, ecx                // how far ahead of an even use of the window
    sub eax, ebp
    mov edx, 0
    cmovl eax, edx
    imul eax, eax, 100
    mov edx, ecx
    shr edx
    add eax, edx
    xor edx, edx
    div ecx
    mov edx, ebx
    sub edx, eax
    PUT ' '
    mov r11d, RED
    cmp edx, 20
    jge 2f
    mov r11d, YELLOW
    cmp edx, 5
    jge 2f
    mov r11d, DIM
    test edx, edx
    jns 2f
    mov r11d, GREEN
2:  call style_r11
    test edx, edx
    js 3f
    SYMBOL AHEAD
    jmp 4f
3:  neg edx
    SYMBOL BEHIND
4:  mov eax, edx
    call put_number
    PUT '%'
    STYLE RESET
5:  cmp r14d, 10
    jae 9f
    PUT ' '
    STYLE DIM
    mov rax, rbp
    call put_duration
    STYLE RESET
9:  ret

// The text at `variable`, as rsi and rcx.
.macro TEXT variable
    mov rcx, [\variable]
    mov esi, offset \variable + 16
    add rcx, rsi
.endm

put_model:
    HAS MODEL, 9f
    cmp r14d, 13
    jae 9f
    TEXT v_name
    cmp rcx, rsi
    jne 1f
    TEXT v_id
1:  call text_width
    test eax, eax
    jz 9f
    SEPARATE
    STYLE BOLD
    mov edx, 32
    call put_text
    STYLE RESET
    HAS EFFORT, 9f
    cmp r14d, 4
    jae 9f
    TEXT v_effort
    call text_width
    test eax, eax
    jz 9f
    PUT ' '
    STYLE DIM
    mov edx, 8
    call put_text
    STYLE RESET
9:  ret

// Where the last edx parts of the path from rbx to rbp start, in rsi; 0 if it has fewer. Changes edx.
last_parts:
    mov rsi, rbp
1:  cmp rsi, rbx
    je 2f
    dec rsi
    cmp byte ptr [rsi], '/'
    jne 1b
    dec edx
    jnz 1b
    inc rsi
    ret
2:  xor esi, esi
    ret

// Move rbp, the end of the path from rbx, to before the slashes there. The first byte stays.
trim_slashes:
    lea rax, [rbx + 1]
    cmp rbp, rax
    jbe 1f
    cmp byte ptr [rbp - 1], '/'
    jne 1f
    dec rbp
    jmp trim_slashes
1:  ret

put_profile:
    HAS PROFILE, 9f
    cmp r14d, 6
    jae 9f
    mov rbx, [v_config]
    mov rbp, [v_config + 8]
    add rbp, rbx
    call trim_slashes
    mov edx, 1
    call last_parts
    test rsi, rsi
    cmovz rsi, rbx
    mov rcx, rbp
    mov rax, rcx
    sub rax, rsi
    cmp rax, 7
    jb 2f
    jne 1f
    cmp dword ptr [rsi], 0x616C632E         // ".cla", "aude"
    jne 2f
    cmp dword ptr [rsi + 3], 0x65647561
    je 9f
    jmp 2f
1:  cmp rax, 8
    je 2f
    mov rdx, 0x2D656475616C632E             // ".claude-"
    cmp rdx, [rsi]
    jne 2f
    add rsi, 8
2:  call text_width
    test eax, eax
    jz 9f
    SEPARATE
    STYLE DIM
    PUT '['
    mov edx, 24
    call put_text
    PUT ']'
    STYLE RESET
9:  ret

put_cwd:
    HAS CWD, 9f
    cmp r14d, 11
    jae 9f
    mov ebx, offset v_cwd + 16
    mov rbp, [v_cwd]
    test rbp, rbp
    jnz 1f
    mov ebx, offset v_workspace + 16
    mov rbp, [v_workspace]
1:  add rbp, rbx
    call trim_slashes
    mov rsi, rbx
    mov rcx, rbp
    call text_width
    test eax, eax
    jz 9f
    xor edx, edx                // rdx: the size of the home folder if the path is in it, or 0
    mov r8, [v_home]
    mov rax, [v_home + 8]
2:  cmp rax, 1
    jbe 3f
    cmp byte ptr [r8 + rax - 1], '/'
    jne 3f
    dec rax
    jmp 2b
3:  mov r9, rbp
    sub r9, rbx
    cmp r9, rax
    jb 6f
    xor r10d, r10d
4:  cmp r10, rax
    je 5f
    mov cl, [rbx + r10]
    cmp cl, [r8 + r10]
    jne 6f
    inc r10
    jmp 4b
5:  cmp r9, rax
    je 51f
    cmp byte ptr [rbx + rax], '/'
    jne 6f
51: mov rdx, rax
6:  mov [v_prefix], rdx
    SEPARATE
    STYLE BLUE
    cmp r14d, 5
    jae 8f
    lea rsi, [rbx + rdx]
    mov rcx, rbp
    call text_width
    cmp qword ptr [v_prefix], 1
    mov edx, eax
    sbb edx, -1                 // one more for "~"
    cmp edx, 40
    ja 7f
    cmp qword ptr [v_prefix], 0
    je 61f
    PUT '~'
61: mov edx, 40
    call put_text
    jmp 89f
7:  mov edx, 2                  // too long: only its last two parts
    call last_parts
    test rsi, rsi
    jz 82f
    SYMBOL ELLIPSIS
    dec rsi
    mov rcx, rbp
    call text_width
    mov edx, 64
    call put_text
    jmp 89f
8:  test rdx, rdx               // only the last part
    jz 81f
    add rdx, rbx
    cmp rdx, rbp
    jne 81f
    PUT '~'
    jmp 89f
81: mov edx, 1
    call last_parts
    test rsi, rsi
    jz 82f
    mov rcx, rbp
    call text_width
    test eax, eax
    jnz 83f
82: mov rsi, rbx                // the whole path; the root has no last part
    mov rcx, rbp
    call text_width
83: mov edx, 40
    call put_text
89: STYLE RESET
9:  ret

put_branch_and_lines:
    xor ebp, ebp                // 1 if there is a branch
    HAS BRANCH, 3f
    cmp r14d, 12
    jae 3f
    mov rax, [v_cwd]
    or rax, [v_workspace]
    jz 3f
    TEXT v_branch
    cmp rcx, rsi
    jne 1f
    mov rsi, [v_outer_branch]
    mov rcx, [v_outer_branch + 8]
    add rcx, rsi
1:  call text_width
    test eax, eax
    jz 3f
    inc ebp
    SEPARATE
    STYLE CYAN
    mov edx, 48
    mov r9d, 16
    cmp r14d, 7
    cmovae edx, r9d
    call put_text
    STYLE RESET
3:  cmp r14d, 3
    jae 9f
    HAS LINES, 9f
    mov rbx, [v_removed]
    xor eax, eax
    test rbx, rbx
    cmovs rbx, rax
    mov rax, [v_added]
    test rax, rax
    js 9f
    mov rcx, rax
    or rcx, rbx
    jz 9f
    test ebp, ebp
    jz 4f
    PUT ' '
    jmp 5f
4:  SEPARATE
5:  STYLE GREEN
    PUT '+'
    call put_number
    STYLE RESET
    PUT ' '
    STYLE RED
    PUT '-'
    mov rax, rbx
    call put_number
    STYLE RESET
9:  ret

put_elapsed:
    HAS ELAPSED, 9f
    cmp r14d, 2
    jae 9f
    mov rax, [v_duration]
    test rax, rax
    js 9f
    SEPARATE
    STYLE DIM
    xor edx, edx
    mov ecx, 1000
    div rcx
    call put_duration
    STYLE RESET
9:  ret

put_version:
    HAS VERSION, 9f
    test r14d, r14d
    jnz 9f
    TEXT v_version
    call text_width
    test eax, eax
    jz 9f
    SEPARATE
    STYLE DIM
    PUT 'v'
    mov edx, 16
    call put_text
    STYLE RESET
9:  ret

// The parts in v_part of the line, at step r14d.
build:
    test byte ptr [v_part], 1
    jz 4f
    HAS CTX, 1f
    mov esi, 0x787463           // "ctx"
    mov edx, 3
    mov rbx, [v_ctx]
    call put_gauge
1:  HAS FIVE, 2f
    mov esi, 0x6835             // "5h"
    mov rbx, [v_five]
    mov rbp, [v_five + 8]
    mov qword ptr [v_window], 18000
    call put_usage
2:  HAS WEEK, 4f
    mov esi, 0x6437             // "7d"
    mov rbx, [v_week]
    mov rbp, [v_week + 8]
    mov qword ptr [v_window], 604800
    call put_usage
4:  test byte ptr [v_part], 2
    jz 9f
    call put_model
    call put_profile
    call put_cwd
    call put_branch_and_lines
    call put_elapsed
    call put_version
9:  ret

.macro JSON_MARKER
    STYLE RED
    mov dword ptr [rdi], 0x6F736A21     // "!jso", "n"
    mov byte ptr [rdi + 4], 'n'
    add rdi, 5
    STYLE RESET
.endm
.macro FLAG_MARKER
    STYLE RED
    mov dword ptr [rdi], 0x616C6621     // "!fla", "g"
    mov byte ptr [rdi + 4], 'g'
    add rdi, 5
    STYLE RESET
.endm

// One line from r12, at the first step of shortening that fits in v_most. The markers are never cut: their width is set aside.
fit:
    mov r12, rdi
    xor r14d, r14d
1:  mov rdi, r12
    xor eax, eax
    cmp r14d, 15
    setb al
    inc eax
    mov [v_gap], rax
    add eax, 5                  // what one marker takes
    mov ecx, [v_markers]
    xor edx, edx
    test ecx, 1
    cmovnz edx, eax
    lea r8d, [rdx + rax]
    test ecx, 2
    cmovnz edx, r8d
    mov eax, [v_most]
    sub eax, edx
    mov edx, 0
    cmovb eax, edx
    mov [v_room], eax
    call build
    or edx, -1
    call measure
    cmp eax, [v_room]
    jbe 3f
    inc r14d
    cmp r14d, 16
    jbe 1b
    mov edx, [v_room]           // nothing left to drop: cut, and close a colour that is still open
    call measure
    mov rdi, r9
2:  cmp r9, r12
    je 3f
    dec r9
    cmp byte ptr [r9], 0x1B
    jne 2b
    cmp byte ptr [r9 + 2], '0'
    je 3f
    STYLE RESET
3:  cmp dword ptr [v_markers], 0
    je 9f
    or edx, -1
    call measure
    mov ebx, eax                // 0 if nothing can be seen before the first marker
    test byte ptr [v_markers], 1
    jz 5f
    test ebx, ebx
    jz 4f
    mov word ptr [rdi], 0x2020
    add rdi, [v_gap]
4:  JSON_MARKER
    inc ebx
5:  test byte ptr [v_markers], 2
    jz 7f
    test ebx, ebx
    jz 6f
    mov word ptr [rdi], 0x2020
    add rdi, [v_gap]
6:  FLAG_MARKER
7:  or edx, -1
    call measure
    cmp eax, [v_most]
    jbe 9f
    mov rdi, r12                // both markers at the least width there is: they stand alone
    test byte ptr [v_markers], 1
    jz 8f
    JSON_MARKER
    test byte ptr [v_markers], 2
    jz 9f
    cmp dword ptr [v_most], 11
    jb 8f
    PUT ' '
8:  FLAG_MARKER
9:  ret

// Render what `scan` found with v_options and v_around. The line goes to rdi; the size is returned in rax.
render:
    push rdi
    movzx eax, byte ptr [v_colour]
    mov ecx, 4
    cmp dword ptr [v_no_colour], 0
    cmovne eax, ecx
    mov r13, [colour_tables + rax * 8]
    mov r15d, offset symbols
    mov eax, offset ascii_symbols
    cmp byte ptr [v_ascii], 0
    cmovne r15, rax
    movzx ecx, byte ptr [v_padding]
    lea ecx, [rcx * 2 + 4]
    mov eax, [v_columns]
    sub eax, ecx
    mov ecx, 10
    cmovb eax, ecx
    cmp eax, ecx
    cmovb eax, ecx
    mov [v_most], rax
    mov ecx, [v_malformed]
    movzx edx, byte ptr [v_is_bad]
    lea edx, [rcx + rdx * 2]
    test ecx, ecx
    jz 1f
    mov rcx, [v_ctx]            // malformed, and nothing at all was read before that?
    and rcx, [v_five]
    and rcx, [v_five + 8]
    and rcx, [v_week]
    and rcx, [v_week + 8]
    and rcx, [v_added]
    and rcx, [v_removed]
    and rcx, [v_duration]
    not rcx
    or rcx, [v_name]
    or rcx, [v_id]
    or rcx, [v_effort]
    or rcx, [v_version]
    or rcx, [v_cwd]
    or rcx, [v_workspace]
    or rcx, [v_branch]
    jz 6f
1:  cmp byte ptr [v_lines], 2
    jae 2f
    mov [v_markers], edx
    mov dword ptr [v_part], 3
    call fit
    jmp 4f
2:  push rdx                    // two lines
    mov dword ptr [v_markers], 0
    mov dword ptr [v_part], 1
    call fit
    pop rdx
    push rdi                    // the end of the first
    PUT 10
    mov [v_markers], edx
    mov dword ptr [v_part], 2
    call fit
    pop rax
    cmp rdi, r12
    jne 3f
    mov rdi, rax                // nothing on the second line
    jmp 4f
3:  cmp rax, [rsp]
    jne 4f
    mov rcx, rdi                // nothing on the first
    sub rcx, r12
    mov rsi, r12
    mov rdi, rax
    rep movsb
4:  cmp rdi, [rsp]
    jne 5f
    call put_program_name
5:  PUT 10
    pop rcx
    mov rax, rdi
    sub rax, rcx
    ret
6:  mov ecx, 5                  // only the markers, after the program's name if there is room
    mov r8d, 11
    test edx, 2
    cmovnz ecx, r8d
    lea r8d, [rcx + 11]
    cmp eax, r8d
    jb 7f
    STYLE DIM
    call put_program_name
    STYLE RESET
    PUT ' '
7:  JSON_MARKER
    test edx, 2
    jz 5b
    cmp eax, ecx
    jb 8f
    PUT ' '
8:  FLAG_MARKER
    jmp 5b

put_program_name:
    mov r10, 0x7461747363636767             // "ggccstat", "us"
    mov [rdi], r10
    mov word ptr [rdi + 8], 0x7375
    add rdi, 10
    ret

#ifdef LIBRARY
// size_t line_asm(const u8 *json, size_t size, const struct options *, const struct around *, u8 *to), as in system.h.
.globl line_asm
line_asm:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    push r8
    mov rax, [rdx]
    mov [v_options], rax
    mov eax, [rdx + 8]
    mov [v_segments], eax
    movups xmm0, [rcx]
    movups [v_around], xmm0
    movups xmm0, [rcx + 16]
    movups [v_around + 16], xmm0
    movups xmm0, [rcx + 32]
    movups [v_around + 32], xmm0
    movups xmm0, [rcx + 48]
    movups [v_around + 48], xmm0
    xchg rsi, rdi
    add rdi, rsi
    call scan
    pop rdi
    call render
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
#else

// ==== the branch, from .git and HEAD, without running git (src/git.zig and the reader in src/os.zig) ==============

.bss
v_arguments: .skip 8
v_variables: .skip 8
v_git_dir: .skip 16
v_ceilings: .skip 16
.balign 8
v_status: .skip 256             // struct statx
.set STATUS_USER, 20; .set STATUS_MODE, 28; .set STATUS_SIZE, 40
v_path: .skip 1032
v_head_path: .skip 1032
v_content: .skip 1032
v_json: .skip 65536
v_output: .skip 4096

.section .rodata
dot_git: .ascii ".git"
head_name: .ascii "HEAD"
nothing: .byte 0

.text
.set NOT_FOUND, -1; .set IS_FOLDER, -2; .set REFUSED, -3

// Read a small regular file of our own, all in one read: r8 its path, r9 the size of that, r10 how many bytes to v_content.
// Returns the size in rax, or one of the above. Keeps rbx, rbp.
read_file:
    push r12
    push r13
    push r14
    push r15
    mov r12, r8
    mov r13, r10
    mov r15, REFUSED
    mov rdi, r8                 // a path with a zero byte is another path
    mov rcx, r9
    xor eax, eax
    test esp, esp               // clear ZF, for when rcx is 0
    repne scasb
    je 9f
    mov byte ptr [r8 + r9], 0
    mov eax, 107                // geteuid
    syscall
    mov r14d, eax
    mov edi, -100               // statx, without mounting anything
    mov rsi, r12
    mov edx, 0x800
    mov r10d, 9
    mov r8d, offset v_status
    mov eax, 332
    syscall
    mov r15, NOT_FOUND
    cmp rax, -2
    je 9f
    cmp rax, -20
    je 9f
    mov r15, REFUSED
    test rax, rax
    jnz 9f
    cmp r14d, [v_status + STATUS_USER]
    jne 9f
    movzx eax, word ptr [v_status + STATUS_MODE]
    and eax, 0xF000
    cmp eax, 0x4000
    jne 1f
    mov r15, IS_FOLDER
    jmp 9f
1:  cmp eax, 0x8000
    jne 9f
    mov edi, -100               // openat: read only, don't wait, close on exec, no controlling terminal
    mov rsi, r12
    mov edx, 0x80900
    xor r10d, r10d
    mov eax, 257
    syscall
    test eax, eax
    js 9f
    mov r12d, eax
    mov edi, eax                // look again, at what was opened: it may have been swapped
    mov esi, offset nothing
    mov edx, 0x1000
    mov r10d, 0x209
    mov r8d, offset v_status
    mov eax, 332
    syscall
    test rax, rax
    jnz 8f
    cmp r14d, [v_status + STATUS_USER]
    jne 8f
    movzx eax, word ptr [v_status + STATUS_MODE]
    and eax, 0xF000
    cmp eax, 0x8000
    jne 8f
2:  mov edi, r12d
    mov esi, offset v_content
    mov rdx, r13
    xor eax, eax
    syscall
    cmp rax, -4
    je 2b
    test rax, rax
    js 8f
    cmp rax, r13
    jae 3f
    cmp rax, [v_status + STATUS_SIZE]
    jne 8f
3:  mov r15, rax
8:  mov edi, r12d
    mov eax, 3
    syscall
9:  mov rax, r15
    pop r15
    pop r14
    pop r13
    pop r12
    ret

// Join the folder rsi, rcx and the name rdx, r8 at rdi. Returns that in r8 and the size in r9. CF if it is too long.
join:
    push rdi
    mov r9, rdi
    lea rax, [rcx + r8]
    cmp rcx, 1
    jb 1f
    cmp byte ptr [rsi + rcx - 1], '/'
    je 2f
1:  inc rax
2:  cmp rax, MOST_PATH
    ja 9f
    mov r10, rax
    sub rax, rcx
    sub rax, r8                 // 1 if there has to be a slash
    rep movsb
    mov byte ptr [rdi], '/'
    add rdi, rax
    mov rsi, rdx
    mov rcx, r8
    rep movsb
    mov r9, r10
    pop r8
    clc
    ret
9:  pop r8
    stc
    ret

// Move rsi on and rcx back past the spaces around the text from rsi to rcx.
trim:
    cmp rsi, rcx
    jae 9f
    movzx eax, byte ptr [rsi]
    call is_space
    jne 1f
    inc rsi
    jmp trim
1:  movzx eax, byte ptr [rcx - 1]
    call is_space
    jne 9f
    dec rcx
    jmp 1b
9:  ret
is_space:
    cmp eax, ' '
    je 1f
    cmp eax, 10
    je 1f
    cmp eax, 13
    je 1f
    cmp eax, 9
1:  ret

// The branch of the git folder rsi, rcx, to v_outer_branch.
read_head:
    mov edi, offset v_head_path
    mov edx, offset head_name
    mov r8d, 4
    call join
    jc 9f
    mov r10d, 513
    call read_file
    cmp rax, 512
    ja 9f                       // also when it is negative
    mov esi, offset v_content
    lea rcx, [rsi + rax]
    call trim
    mov rax, rcx
    sub rax, rsi
    cmp rax, 4
    jb 9f
    cmp dword ptr [rsi], 0x3A666572         // "ref:"
    jne 5f
    add rsi, 4
    call trim
    mov rax, rcx
    sub rax, rsi
    cmp rax, 11
    jb 1f
    mov rdx, 0x6165682F73666572             // "refs/hea", "ds/"
    cmp rdx, [rsi]
    jne 1f
    cmp dword ptr [rsi + 7], 0x2F736461     // "ads/"
    jne 1f
    add rsi, 11
    sub rax, 11
1:  cmp rax, 8
    jne 2f
    mov rdx, 0x64696C61766E692E             // ".invalid": a reftable, whose branch is not in this file
    cmp rdx, [rsi]
    je 9f
2:  mov rdx, rsi
3:  cmp rdx, rcx
    jae 4f
    movzx eax, byte ptr [rdx]
    call is_space
    je 9f
    inc rdx
    jmp 3b
4:  sub rcx, rsi
    mov eax, 128
    cmp rcx, rax
    cmova rcx, rax
    jmp 8f
5:  cmp rax, 40                 // or a commit, of which we show 7 digits
    je 6f
    cmp rax, 64
    jne 9f
6:  mov rdx, rsi
7:  movzx eax, byte ptr [rdx]
    sub eax, '0'
    cmp eax, 9
    jbe 71f
    or eax, 0x20
    sub eax, 0x31
    cmp eax, 5
    ja 9f
71: inc rdx
    cmp rdx, rcx
    jb 7b
    mov ecx, 7
8:  mov [v_outer_branch], rsi
    mov [v_outer_branch + 8], rcx
9:  ret

// Find the branch for the folder from rbx to rbp, to v_outer_branch.
find_branch:
    cmp rbx, rbp
    jae 9f
    cmp byte ptr [rbx], '/'
    jne 9f
    call trim_slashes
    mov rdx, [v_git_dir]
    mov r8, [v_git_dir + 8]
    test r8, r8
    jnz 5f
    push r12
    mov r12d, 32                // the folder and 31 above it
1:  mov rsi, rbx
    mov rcx, rbp
    sub rcx, rbx
    mov edx, offset dot_git
    mov r8d, 4
    mov edi, offset v_path
    call join
    jc 8f
    push r8
    push r9
    mov r10d, 1025
    call read_file
    pop rcx
    pop rsi
    cmp rax, IS_FOLDER
    je 7f
    cmp rax, NOT_FOUND
    jne 4f
    lea rax, [rbx + 1]          // one folder up
    cmp rbp, rax
    jbe 8f
2:  dec rbp
    cmp byte ptr [rbp], '/'
    jne 2b
    cmp rbp, rbx
    jne 3f
    inc rbp
3:  call trim_slashes
    call is_ceiling
    je 8f
    dec r12d
    jnz 1b
    jmp 8f
4:  cmp rax, 1024               // a worktree or a submodule: a file that names the real folder
    ja 8f
    mov esi, offset v_content
    lea rcx, [rsi + rax]
    call trim
    mov rax, rcx
    sub rax, rsi
    cmp rax, 7
    jb 8f
    cmp dword ptr [rsi], 0x64746967         // "gitd", "dir:"
    jne 8f
    cmp dword ptr [rsi + 3], 0x3A726964
    jne 8f
    add rsi, 7
    call trim
    mov rdx, rsi
    mov r8, rcx
    sub r8, rsi
    jz 8f
    pop r12
5:  cmp byte ptr [rdx], '/'     // the git folder rdx, r8, which may be relative to rbx
    je 6f
    mov rsi, rbx
    mov rcx, rbp
    sub rcx, rbx
    mov edi, offset v_path
    call join
    jc 9f
    mov rdx, r8
    mov r8, r9
6:  mov rsi, rdx
    mov rcx, r8
    jmp read_head
7:  pop r12
    jmp read_head
8:  pop r12
9:  ret

// Is the folder from rbx to rbp one of v_ceilings, which are parted by colons? ZF is the answer.
is_ceiling:
    mov rsi, [v_ceilings]
    mov rcx, [v_ceilings + 8]
    add rcx, rsi
1:  mov rdx, rsi                // rsi to rdx: one of them
2:  cmp rdx, rcx
    jae 3f
    cmp byte ptr [rdx], ':'
    je 3f
    inc rdx
    jmp 2b
3:  cmp rdx, rsi
    je 6f
    cmp byte ptr [rsi], '/'
    jne 6f
    mov r8, rdx
4:  lea rax, [r8 - 1]
    cmp rax, rsi
    jbe 5f
    cmp byte ptr [rax], '/'
    jne 5f
    mov r8, rax
    jmp 4b
5:  sub r8, rsi
    mov rax, rbp
    sub rax, rbx
    cmp r8, rax
    jne 6f
51: mov r9b, [rsi + rax - 1]
    cmp r9b, [rbx + rax - 1]
    jne 6f
    dec rax
    jnz 51b
    ret                         // ZF, from dec
6:  lea rsi, [rdx + 1]
    cmp rsi, rcx
    jb 1b
    test rsp, rsp               // not ZF
    ret

// ==== flags (src/flags.zig) and the program (src/main.zig) =====================================================

.section .rodata
.macro name string
.byte 8f - 9f
9: .ascii "\string"
8:
.endm
plain_flags: name "ascii"; name "no-git"; name "version"; name "help"; .byte 0
value_flags: name "lines"; name "color"; name "segments"; name "bar"; name "padding"; .byte 0
colour_names: name "auto"; name "16"; name "256"; name "true"; name "none"; .byte 0
segment_names: name "ctx"; name "5h"; name "7d"; name "model"; name "effort"; name "profile"; name "cwd"; name "branch"; name "lines"; name "elapsed"
    name "version"; .byte 0
.balign 8
value_actions: .quad flag_lines, flag_color, flag_segments, flag_bar, flag_padding
n_columns: name "COLUMNS"
n_no_color: name "NO_COLOR"
n_home: name "HOME"
n_config: name "CLAUDE_CONFIG_DIR"
n_git_dir: name "GIT_DIR"
n_ceilings: name "GIT_CEILING_DIRECTORIES"
#ifdef HOOKS
n_now: name "GGCC_TEST_NOW"
#endif
version: .ascii "ggccstatus 1.1.0-asm-experiment\n"
version_end:
help: .ascii "ggccstatus (assembly experiment) - status line for Claude Code. Reads the statusline JSON on stdin.\n\n"
#define LINE(text) .ascii text
#include "help.inc"

help_end:

.text
// Which of the names at rdx is the text rsi, rcx: 0 and up in eax, or -1. Changes rdx, r8, r9.
look_up:
    xor eax, eax
1:  movzx r8d, byte ptr [rdx]
    inc rdx
    test r8d, r8d
    jz 4f
    cmp r8, rcx
    jne 3f
    xor r9d, r9d
2:  mov r10b, [rsi + r9]
    cmp r10b, [rdx + r9]
    jne 3f
    inc r9
    cmp r9, rcx
    jne 2b
    ret
3:  add rdx, r8
    inc eax
    jmp 1b
4:  or eax, -1
    ret

// The text rsi, rcx as a whole number of at most edx digits, in rax, or -1. Keeps rsi and rcx.
whole_number:
    or rax, -1
    test rcx, rcx
    jz 9f
    cmp rcx, rdx
    ja 9f
    xor eax, eax
    xor r8d, r8d
1:  movzx r9d, byte ptr [rsi + r8]
    sub r9d, '0'
    cmp r9d, 9
    ja 8f
    lea rax, [rax + rax * 4]
    lea rax, [r9 + rax * 2]
    inc r8
    cmp r8, rcx
    jne 1b
    ret
8:  or rax, -1
9:  ret

// The variable whose name is at rdx, as rsi, rcx; empty if it isn't set. Changes rax, r8 to r11.
variable:
    movzx r8d, byte ptr [rdx]
    inc rdx
    mov r11, [v_variables]
1:  mov rsi, [r11]
    add r11, 8
    test rsi, rsi
    jz 5f
    xor r9d, r9d
2:  mov al, [rsi + r9]
    cmp r9, r8
    je 3f
    cmp al, [rdx + r9]
    jne 1b
    inc r9
    jmp 2b
3:  cmp al, '='
    jne 1b
    lea rsi, [rsi + r9 + 1]
// The size of the text at rsi, which ends with a zero byte, in rcx.
string_size:
    or rcx, -1
4:  inc rcx
    cmp byte ptr [rsi + rcx], 0
    jne 4b
    ret
5:  xor ecx, ecx
    ret

// Read the first 64 KiB of the input to v_json; the size in rbx. The rest is read too, so that the writer never waits.
read_input:
    xor ebx, ebx
0:  xor ebp, ebp                // how often we waited
1:  lea rsi, [v_json + rbx]
    mov edx, 65536
    sub edx, ebx
    jnz 2f
    mov esi, offset v_output    // not in use yet
    mov edx, 4096
2:  xor edi, edi
    xor eax, eax
    syscall
    cmp rax, -4
    je 1b
    cmp rax, -11
    je 4f
    test rax, rax
    jle 9f
    cmp ebx, 65536
    jae 0b
    add rbx, rax
    jmp 0b
4:  inc ebp                     // the parent made it non-blocking, which isn't the end of the input: ppoll
    cmp ebp, 1024
    ja 9f
    push 0
    mov dword ptr [rsp + 4], 1
    mov rdi, rsp
    mov esi, 1
    xor edx, edx
    xor r10d, r10d
    mov eax, 271
    syscall
    pop rcx
    test rax, rax
    jns 1b
    cmp rax, -4
    je 1b
9:  ret

// Print the text from rsi to rbx, and stop.
print_and_exit:
    mov rdx, rbx
    sub rdx, rsi
    jbe exit
    mov edi, 1
    mov eax, 1
    syscall
    cmp rax, -4
    je print_and_exit
    test rax, rax
    jle exit
    add rsi, rax
    jmp print_and_exit
exit:
    xor edi, edi
    mov eax, 231
    syscall
    ud2

show_help:
    mov esi, offset help
    mov ebx, offset help_end
    jmp print_and_exit
show_version:
    mov esi, offset version
    mov ebx, offset version_end
    jmp print_and_exit

// Apply the argument rsi. It can only fail by setting v_is_bad.
apply:
    call string_size
    lea rax, [rcx - 3]
    cmp rax, 125                // 3 to 128 bytes
    ja bad_flag
    cmp word ptr [rsi], 0x2D2D
    jne bad_flag
    add rsi, 2
    sub rcx, 2
    xor r8d, r8d
1:  cmp byte ptr [rsi + r8], '='
    je 2f
    inc r8
    cmp r8, rcx
    jne 1b
    mov edx, offset plain_flags
    call look_up
    cmp eax, 2
    je show_version
    cmp eax, 3
    je show_help
    ja bad_flag
    mov byte ptr [v_ascii + rax], 1         // v_no_git is the next one
    ret
2:  lea r11, [rsi + r8 + 1]     // the value
    lea rbx, [rsi + rcx]
    sub rbx, r11
    mov rcx, r8
    mov edx, offset value_flags
    test rcx, rcx
    jz bad_flag
    call look_up
    test eax, eax
    js bad_flag
    mov rsi, r11
    mov rcx, rbx
    mov r11, [value_actions + rax * 8]
    mov edx, 4
    call whole_number
    jmp r11
flag_lines:
    cmp rcx, 1
    jne bad_flag
    lea rdx, [rax - 1]
    cmp rdx, 1
    ja bad_flag
    mov [v_lines], al
    ret
flag_bar:
    test rax, rax
    jz 1f
    lea rdx, [rax - 4]
    cmp rdx, 12
    ja bad_flag
1:  mov [v_bar], al
    ret
flag_padding:
    cmp rax, 8
    ja bad_flag
    mov [v_padding], al
    ret
flag_color:
    mov edx, offset colour_names
    call look_up
    test eax, eax
    js bad_flag
    mov [v_colour], al
    ret
flag_segments:
    lea r11, [rsi + rcx]        // the end
    xor ebx, ebx
1:  xor ecx, ecx
2:  lea rax, [rsi + rcx]
    cmp rax, r11
    je 3f
    cmp byte ptr [rax], '+'
    je 3f
    inc rcx
    jmp 2b
3:  test rcx, rcx
    jz bad_flag
    mov edx, offset segment_names
    call look_up
    test eax, eax
    js bad_flag
    bts ebx, eax
    add rsi, rcx
    cmp rsi, r11
    lea rsi, [rsi + 1]
    jne 1b
    mov [v_segments], ebx
    ret
bad_flag:
    mov byte ptr [v_is_bad], 1
    ret

.globl _start
_start:
    xor ebp, ebp
    mov r12, [rsp]              // how many arguments, with the program's own name
    lea r13, [rsp + 16]
    lea rax, [rsp + r12 * 8 + 16]
    mov [v_variables], rax
    mov dword ptr [v_options], 0x00080001   // one line, automatic colours, 8 cells
    mov dword ptr [v_segments], 2047
#ifdef BENCH                    // the pure work, many times over, as zig-helpers/rattle_bench.zig does it
    mov rsi, [r13]
    call string_size
    mov edx, 18
    call whole_number
    push rax
    call read_input
    push rbx
    mov rax, 1796341000
    mov [v_now], rax
    mov dword ptr [v_columns], 200
    mov qword ptr [v_home], offset bench_home
    mov qword ptr [v_home + 8], 10
    mov qword ptr [v_outer_branch], offset bench_branch
    mov qword ptr [v_outer_branch + 8], 4
1:  mov esi, offset v_json
    mov rdi, [rsp]
    add rdi, rsi
    call scan
    mov edi, offset v_output
    call render
    dec qword ptr [rsp + 8]
    jnz 1b
    jmp print_line
.section .rodata
bench_home: .ascii "/home/user"
bench_branch: .ascii "main"
.text
#endif
    mov r14d, 32                // the most flags
1:  dec r12
    jle 3f
    dec r14d
    js 2f
    mov rsi, [r13]
    add r13, 8
    call apply
    jmp 1b
2:  call bad_flag
3:  sub rsp, 64                 // by hand in a terminal, explain instead of waiting for input that never comes
    xor edi, edi
    mov esi, 0x5401
    mov rdx, rsp
    mov eax, 16
    syscall
    test rax, rax
    jz show_help
    call read_input
    mov esi, offset v_json
    lea rdi, [rsi + rbx]
    call scan

    xor edi, edi                // the time
    mov rsi, rsp
    mov eax, 228
    syscall
    test rax, rax
    jnz 4f
    mov rax, [rsp]
    mov [v_now], rax
4:
#ifdef HOOKS
    mov edx, offset n_now
    call variable
    mov edx, 18
    call whole_number
    test rax, rax
    js 5f
    mov [v_now], rax
5:
#endif
    mov edx, offset n_columns
    call variable
    mov edx, 18
    call whole_number
    lea rcx, [rax - 1]
    mov edx, 80
    cmp rcx, 99999
    cmovae eax, edx
    mov [v_columns], eax
    mov edx, offset n_no_color
    call variable
    mov [v_no_colour], ecx
    mov edx, offset n_home
    call variable
    cmp rcx, MOST_PATH          // one that is too long counts as unset, since a part of it is another folder
    ja 6f
    mov [v_home], rsi
    mov [v_home + 8], rcx
6:  mov edx, offset n_config
    call variable
    cmp rcx, MOST_PATH
    ja 7f
    mov [v_config], rsi
    mov [v_config + 8], rcx
7:  cmp qword ptr [v_branch], 0
    jne 9f
    cmp byte ptr [v_no_git], 0
    jne 9f
    HAS BRANCH, 9f
    mov edx, offset n_git_dir
    call variable
    cmp rcx, MOST_PATH          // without the whole of these we could look where the user ruled it out
    ja 9f
    mov [v_git_dir], rsi
    mov [v_git_dir + 8], rcx
    mov edx, offset n_ceilings
    call variable
    cmp rcx, MOST_PATH
    ja 9f
    mov [v_ceilings], rsi
    mov [v_ceilings + 8], rcx
    mov ebx, offset v_cwd
    cmp qword ptr [rbx], 0
    jne 8f
    mov ebx, offset v_workspace
8:  cmp qword ptr [rbx + 8], 0  // a folder that was cut is another folder
    jne 9f
    mov rbp, [rbx]
    add rbx, 16
    add rbp, rbx
    call find_branch
9:  mov edi, offset v_output
    call render
print_line:
    mov esi, offset v_output
    lea rbx, [rsi + rax]
    jmp print_and_exit
#endif

.section .note.GNU-stack, "", @progbits
