;; wat2wasm fib.wat && wasm2wat -v fib.wasm -o fib-out.wat 2> fib-out.txt && wasmer run fib.wasm

;; 1. The Setup: I need to talk to the OS to print stuff.
;; I'm importing 'fd_write' from WASI (wasi_snapshot_preview1) which acts like the POSIX write system call.
(import "wasi_snapshot_preview1" "fd_write"
  (func $fd-write
    (param $fd i32) 
    (param $iovec i32)
    (param $len i32)
    (param $written i32)
    (result i32)
  )
)

;; I'm requesting 1 page of Linear Memory (64 Kilobytes). Think of this as my giant raw char array.
(memory (export "memory") 1)

;; I'm creating a global variable for my manual stack pointer.
;; I'm initializing it to byte 1024. Memory 0-1023 will be my dynamic shadow stack, and 1024+ is for my hardcoded data.
(global $stack-top (mut i32) (i32.const 1024))

;; 5. The Main Loop (My Orchestrator)
;; '_start' is the standard entry point for a WASI executable.
(func $main (export "_start")
  (local $n i32)
  loop $each
    ;; Calling my print functions with the memory addresses of my hardcoded strings (1024, 1032, 1040)
    (call $print (i32.const 1024))          ;; Prints "fib("
    (call $print-i32 (local.get $n))        ;; Prints the current value of n
    (call $print (i32.const 1032))          ;; Prints ") = "
    
    ;; This is the core: I call my $fib function with n, then pass that result directly to $print-i32!
    (call $print-i32 (call $fib (local.get $n)))
    
    (call $print (i32.const 1040))          ;; Prints "\n"
    
    ;; Increment n by 1
    (local.tee $n (i32.add (local.get $n) (i32.const 1)))
    
    ;; Loop condition: if n <= 9, branch back to the top of $each
    (i32.le_s (i32.const 9))
    br_if $each
  end
)

;; 4. My Core Logic: The Recursive Fibonacci Sequence
;; Fn = Fn-1 + Fn-2
(func $fib (param $n i32) (result i32)
  (local $result i32)
  
  ;; Base case 1: if n <= 0, return 0
  (i32.le_s (local.get $n) (i32.const 0))
  if
    (local.set $result (i32.const 0))
  else
    ;; Base case 2: if n == 1, return 1
    (i32.eq (local.get $n) (i32.const 1))
    if (result i32)
      i32.const 1
    else
      ;; Recursive step: call fib(n-2) and fib(n-1), then add them together
      (i32.add
        (call $fib (i32.sub (local.get $n) (i32.const 2)))
        (call $fib (i32.sub (local.get $n) (i32.const 1)))
      )
    end
    local.set $result
  end
  
  ;; Push the final result to the execution stack so it implicitly returns
  local.get $result
)

;; 6. Printing Text using WASI
(func $print (param $text i32)
  (local $iovec i32)
  (local $nwritten i32)
  
  ;; I need to allocate an iovec struct in linear memory for fd_write.
  ;; So I push 8 bytes to my shadow stack for iovec, and 4 for nwritten.
  (local.set $iovec (call $stack-push (i32.const 8)))
  (local.set $nwritten (call $stack-push (i32.const 4)))
  
  ;; Store the string pointer and its length into my newly allocated iovec struct
  (i32.store (local.get $iovec) (i32.add (local.get $text) (i32.const 4)))
  (i32.store
    (i32.add (local.get $iovec) (i32.const 4)) (i32.load (local.get $text))
  )
  
  ;; Call the OS to actually print to stdout (file descriptor 1)
  (call $fd-write
    (i32.const 1) (local.get $iovec) (i32.const 1) (local.get $nwritten)
  )
  drop ;; Ignore the return code from fd_write to keep the stack clean
  
  ;; Clean up my manual stack
  (call $stack-pop (i32.const 12))
)

;; 6b. The Hard Part: Printing Integers
;; Wasm doesn't know how to turn the integer '13' into the characters '1' and '3', so I have to do string formatting manually!
(func $print-i32 (export "print-i32") (param $n i32)
  (local $temp i32)
  (local $neg i32)
  (local $text i32)
  (local $buffer i32)
  (local $cursor i32)
  
  ;; Allocate 16 bytes on my shadow stack to build the string buffer
  (local.set $text (call $stack-push (i32.const 16)))
  (local.set $buffer (i32.add (local.get $text) (i32.const 4)))
  (local.set $cursor (local.get $buffer))
  
  ;; Handle negative numbers by adding a '-' (which is 0x2d in ASCII)
  (local.tee $neg (i32.lt_s (local.get $n) (i32.const 0)))
  if
    (i32.store8 (local.get $cursor) (i32.const 0x2d))
    (local.set $cursor (i32.add (local.get $cursor) (i32.const 1)))
    (local.set $n (i32.sub (i32.const 0) (local.get $n)))
  end
  
  ;; First pass: divide by 10 in a loop just to figure out how many digits I have
  (local.set $temp (local.get $n))
  loop $size
    (local.set $cursor (i32.add (local.get $cursor) (i32.const 1)))
    (local.tee $temp (i32.div_u (local.get $temp) (i32.const 10)))
    (i32.ne (i32.const 0))
    br_if $size
  end
  
  ;; Store the final string size at the start of my struct
  (i32.store (local.get $text)
    (i32.sub (local.get $cursor) (local.get $buffer))
  )
  
  ;; Second pass: extract digits back to front, add 0x30 to get the ASCII character, and store it in memory
  loop $digits
    (local.set $cursor (i32.sub (local.get $cursor) (i32.const 1)))
    (i32.store8 (local.get $cursor)
      (i32.add (i32.rem_u (local.get $n) (i32.const 10)) (i32.const 0x30))
    )
    (local.tee $n (i32.div_u (local.get $n) (i32.const 10)))
    (i32.ne (i32.const 0))
    br_if $digits
  end
  
  ;; Now that my string is fully built in memory, call my normal print function!
  (call $print (local.get $text))
  (call $stack-pop (i32.const 16)) ;; Free the memory!
)

;; 3. My Manual Memory Management (The Shadow Stack)
;; Wasm doesn't let me take the address of a local variable, so I have to manage my own heap allocations in Linear Memory.
(func $stack-pop (param $n i32)
  ;; This acts like 'free()'. I add bytes back to my stack pointer to reclaim memory.
  (global.set $stack-top (i32.add (global.get $stack-top) (local.get $n)))
)

(func $stack-push (param $n i32) (result i32)
  (local $address i32)
  ;; This acts like 'malloc()'. My stack grows downwards from 1024, so I subtract bytes to allocate space.
  (global.set $stack-top
    (local.tee $address (i32.sub (global.get $stack-top) (local.get $n)))
  )
  local.get $address
)

;; 2. Hardcoded Strings (My Data Section)
;; I'm hardcoding my UI strings starting at byte 1024. 
;; The first 4 bytes (e.g., \04\00\00\00) indicate the length of the string, exactly how high-level compilers do it under the hood!
(data $message0 (i32.const 1024) "\04\00\00\00fib(")
(data $message1 (i32.const 1032) "\04\00\00\00) = ")
(data $message2 (i32.const 1040) "\01\00\00\00\n\00\00\00")
