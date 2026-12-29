//! Large short-lived tensor buffers otherwise stay cached in Darwin malloc
//! after the last model is gone. Map them directly, using the original Layout
//! to choose the same allocator at free time. Small objects use System.
use std::alloc::{GlobalAlloc, Layout, System};
use std::ffi::c_void;
use std::ptr;

unsafe extern "C" {
    fn mmap(
        addr: *mut c_void,
        len: usize,
        prot: i32,
        flags: i32,
        fd: i32,
        offset: i64,
    ) -> *mut c_void;
    fn munmap(addr: *mut c_void, len: usize) -> i32;
}
struct Pages;
#[global_allocator]
static ALLOC: Pages = Pages;
fn mapped(layout: Layout) -> bool {
    layout.size() >= 16384 && layout.align() <= 16384
}
unsafe impl GlobalAlloc for Pages {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        if !mapped(l) {
            return unsafe { System.alloc(l) };
        }
        // arm64 macOS page size 16 KiB, PROT_READ|WRITE, MAP_PRIVATE|ANON
        let p = unsafe { mmap(ptr::null_mut(), l.size(), 3, 0x1002, -1, 0) };
        if p as usize == usize::MAX {
            ptr::null_mut()
        } else {
            p.cast()
        }
    }
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        if mapped(l) {
            unsafe { self.alloc(l) }
        } else {
            unsafe { System.alloc_zeroed(l) }
        }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        if mapped(l) {
            unsafe {
                munmap(p.cast(), l.size());
            }
        } else {
            unsafe { System.dealloc(p, l) }
        }
    }
}
