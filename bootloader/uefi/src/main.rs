//! lingboot -- the LingOS UEFI loader (EFI/BOOT/BOOTX64.EFI on the ISO's EFI
//! partition). It replaces GRUB on UEFI machines: GRUB-EFI's Multiboot2 path
//! page-faults on firmware that write-protects loaded images (OVMF does; newer
//! PC firmware may), and it cannot be fixed from the kernel side.
//!
//! What it does, in order:
//! 1. reads `\boot\wm.elf` (the same Multiboot2 kernel ELF GRUB boots on BIOS
//!    machines) from the partition it was started from;
//! 2. picks a GOP video mode no larger than 2560x1600 (the kernel's back
//!    buffer size) and notes the framebuffer, which on a PC with a discrete
//!    GPU may be far above 4 GiB (an RTX 3060 Ti's BAR1 sits at 256 GiB);
//! 3. checks that the kernel's physical range (it is linked at 1 MiB) is RAM
//!    the firmware gives up at ExitBootServices, and that this loader's code,
//!    stack and buffers lie outside it -- otherwise it says so and stops;
//! 4. exits boot services, switches to its own identity page tables (so no
//!    firmware page protection can fault the copy), copies the ELF segments
//!    into place and zeroes .bss;
//! 5. writes a Multiboot2 information structure (framebuffer tag 8, memory
//!    map tag 6, and a command line, tag 1, naming the partition it came
//!    from: `lingboot bootdev=<usb|sata:N|nvme|...> bootpart=gpt:<unique GUID
//!    bytes in hex>` -- how the kernel tells the disk it booted from, e.g. so
//!    the disk installer never erases it) into low memory and enters the
//!    kernel the way GRUB does: 32-bit protected mode, paging off,
//!    EAX = 0x36D76289, EBX = the info.
//!
//! No crates: the few UEFI structures it needs are declared here.
#![no_std]
#![no_main]

use core::arch::{asm, global_asm};
use core::ffi::c_void;
use core::ptr;

type Handle = *mut c_void;
type Status = usize;
/// The largest screen the kernel's back buffer holds (ling-kernel drivers/framebuffer.rs).
const MAX_W: u32 = 2560;
const MAX_H: u32 = 1600;
const EFI_SUCCESS: Status = 0;
const EFI_BUFFER_TOO_SMALL: Status = (1 << 63) | 5;

#[repr(C)]
#[derive(Clone, Copy)]
struct Guid(u32, u16, u16, [u8; 8]);

const LOADED_IMAGE_GUID: Guid = Guid(0x5B1B31A1, 0x9562, 0x11D2, [0x8E, 0x3F, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B]);
const SIMPLE_FS_GUID: Guid = Guid(0x964E5B22, 0x6459, 0x11D2, [0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B]);
const FILE_INFO_GUID: Guid = Guid(0x09576E92, 0x6D3F, 0x11D2, [0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B]);
const DEVICE_PATH_GUID: Guid = Guid(0x09576E91, 0x6D3F, 0x11D2, [0x8E, 0x39, 0x00, 0xA0, 0xC9, 0x69, 0x72, 0x3B]);
const GOP_GUID: Guid = Guid(0x9042A9DE, 0x23DC, 0x4A38, [0x96, 0xFB, 0x7A, 0xDE, 0xD0, 0x80, 0x51, 0x6A]);
/// EFI_EDID_ACTIVE_PROTOCOL / EFI_EDID_DISCOVERED_PROTOCOL: the monitor's
/// EDID as the graphics driver read it ({ u32 size, u8* edid }).
const EDID_ACTIVE_GUID: Guid = Guid(0xBD8C1056, 0x9F36, 0x44EC, [0x92, 0xA8, 0xA6, 0x33, 0x7F, 0x81, 0x79, 0x86]);
const EDID_DISCOVERED_GUID: Guid = Guid(0x1C0C34F6, 0xD380, 0x41FA, [0xA0, 0x49, 0x8A, 0xD0, 0x6C, 0x1A, 0x66, 0xAA]);

#[repr(C)]
struct EdidProto {
    size: u32,
    edid: *const u8,
}

/// What else the EDID base block says about the monitor: its picture size in
/// mm (for the DPI), the highest refresh its range-limits descriptor allows,
/// and its name (spaces as '_', for the command line).
struct MonitorExtra {
    mm: (u32, u32),
    max_hz: u32,
    name: [u8; 13],
    name_len: usize,
}
static mut MONITOR_EXTRA: MonitorExtra = MonitorExtra { mm: (0, 0), max_hz: 0, name: [0; 13], name_len: 0 };

unsafe fn monitor_extra(b: &[u8]) {
    let x = &mut *(&raw mut MONITOR_EXTRA);
    // the preferred timing's image size (mm), else the base block's cm size
    let d = &b[54..72];
    let (wmm, hmm) = (d[12] as u32 | ((d[14] as u32 & 0xF0) << 4), d[13] as u32 | ((d[14] as u32 & 0x0F) << 8));
    x.mm = if wmm > 0 && hmm > 0 { (wmm, hmm) } else { (b[21] as u32 * 10, b[22] as u32 * 10) };
    for k in 0..4 {
        let o = 54 + k * 18;
        let d = &b[o..o + 18];
        if d[0] != 0 || d[1] != 0 {
            continue; // a timing, not a display descriptor
        }
        match d[3] {
            // range limits: max vertical rate (+255 Hz when byte 4 bit 1 says so)
            0xFD => x.max_hz = d[6] as u32 + if d[4] & 0x02 != 0 { 255 } else { 0 },
            0xFC => {
                let mut n = 0;
                for &c in &d[5..18] {
                    if c == b'\n' || c == 0 {
                        break;
                    }
                    x.name[n] = if c.is_ascii_alphanumeric() || c == b'-' || c == b'.' { c } else { b'_' };
                    n += 1;
                }
                while n > 0 && x.name[n - 1] == b'_' {
                    n -= 1;
                }
                x.name_len = n;
            },
            _ => {},
        }
    }
}

/// The monitor's preferred timing (EDID base block, first detailed timing
/// descriptor): (width, height, refresh Hz). Also fills `MONITOR_EXTRA`.
unsafe fn monitor_native(locate: extern "efiapi" fn(*const Guid, *mut c_void, *mut *mut c_void) -> Status) -> Option<(u32, u32, u32)> {
    for g in [&EDID_ACTIVE_GUID, &EDID_DISCOVERED_GUID] {
        let mut p: *mut c_void = ptr::null_mut();
        if locate(g, ptr::null_mut(), &mut p) != EFI_SUCCESS || p.is_null() {
            continue;
        }
        let e = &*(p as *const EdidProto);
        if e.size < 128 || e.edid.is_null() {
            continue;
        }
        let b = core::slice::from_raw_parts(e.edid, 128);
        if b[0..8] != [0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0] {
            continue;
        }
        let d = &b[54..72];
        let clk = u16::from_le_bytes([d[0], d[1]]) as u64 * 10_000; // Hz
        if clk == 0 {
            continue; // not a timing descriptor
        }
        let ha = d[2] as u64 | ((d[4] as u64 & 0xF0) << 4);
        let hb = d[3] as u64 | ((d[4] as u64 & 0x0F) << 8);
        let va = d[5] as u64 | ((d[7] as u64 & 0xF0) << 4);
        let vb = d[6] as u64 | ((d[7] as u64 & 0x0F) << 8);
        let total = (ha + hb) * (va + vb);
        if ha == 0 || va == 0 || total == 0 {
            continue;
        }
        let hz = ((clk + total / 2) / total) as u32;
        monitor_extra(b);
        return Some((ha as u32, va as u32, hz));
    }
    None
}

#[repr(C)]
struct TableHeader {
    signature: u64,
    revision: u32,
    header_size: u32,
    crc32: u32,
    reserved: u32,
}

#[repr(C)]
struct SystemTable {
    hdr: TableHeader,
    firmware_vendor: *const u16,
    firmware_revision: u32,
    console_in_handle: Handle,
    con_in: *mut c_void,
    console_out_handle: Handle,
    con_out: *mut TextOut,
    stderr_handle: Handle,
    stderr: *mut c_void,
    runtime: *mut c_void,
    boot: *mut BootServices,
    n_tables: usize,
    tables: *mut c_void,
}

#[repr(C)]
struct TextOut {
    reset: usize,
    output_string: extern "efiapi" fn(*mut TextOut, *const u16) -> Status,
}

/// The boot services table: function pointers by their index in the UEFI spec.
#[repr(C)]
struct BootServices {
    hdr: TableHeader,
    f: [usize; 44],
}

const BS_ALLOCATE_PAGES: usize = 2;
const BS_FREE_PAGES: usize = 3;
const BS_GET_MEMORY_MAP: usize = 4;
const BS_ALLOCATE_POOL: usize = 5;
const BS_HANDLE_PROTOCOL: usize = 16;
const BS_EXIT_BOOT_SERVICES: usize = 26;
const BS_STALL: usize = 28;
const BS_SET_WATCHDOG: usize = 29;
const BS_LOCATE_PROTOCOL: usize = 37;

const ALLOCATE_ANY_PAGES: u32 = 0;
const ALLOCATE_ADDRESS: u32 = 2;
const LOADER_DATA: u32 = 2;

#[repr(C)]
struct LoadedImage {
    revision: u32,
    parent: Handle,
    system_table: *mut SystemTable,
    device: Handle,
    file_path: *mut c_void,
    reserved: *mut c_void,
    load_options_size: u32,
    load_options: *mut c_void,
    image_base: *mut c_void,
    image_size: u64,
    code_type: u32,
    data_type: u32,
    unload: usize,
}

#[repr(C)]
struct SimpleFs {
    revision: u64,
    open_volume: extern "efiapi" fn(*mut SimpleFs, *mut *mut File) -> Status,
}

#[repr(C)]
struct File {
    revision: u64,
    open: extern "efiapi" fn(*mut File, *mut *mut File, *const u16, u64, u64) -> Status,
    close: extern "efiapi" fn(*mut File) -> Status,
    delete: usize,
    read: extern "efiapi" fn(*mut File, *mut usize, *mut u8) -> Status,
    write: usize,
    get_position: usize,
    set_position: usize,
    get_info: extern "efiapi" fn(*mut File, *const Guid, *mut usize, *mut u8) -> Status,
}

#[repr(C)]
struct Gop {
    query_mode: extern "efiapi" fn(*mut Gop, u32, *mut usize, *mut *mut ModeInfo) -> Status,
    set_mode: extern "efiapi" fn(*mut Gop, u32) -> Status,
    blt: usize,
    mode: *mut GopMode,
}

#[repr(C)]
struct GopMode {
    max_mode: u32,
    mode: u32,
    info: *mut ModeInfo,
    size_of_info: usize,
    fb_base: u64,
    fb_size: usize,
}

#[repr(C)]
struct ModeInfo {
    version: u32,
    hres: u32,
    vres: u32,
    pixel_format: u32,
    masks: [u32; 4],
    pixels_per_scanline: u32,
}

static mut ST: *mut SystemTable = ptr::null_mut();

unsafe fn bs() -> &'static BootServices {
    &*(*ST).boot
}

unsafe fn bsf<T>(i: usize) -> T {
    core::mem::transmute_copy(&bs().f[i])
}

// ── console ─────────────────────────────────────────────────────────────────

fn print(s: &str) {
    unsafe {
        if ST.is_null() || (*ST).con_out.is_null() {
            return;
        }
        let mut buf = [0u16; 160];
        let mut n = 0;
        for c in s.chars() {
            if n + 3 >= buf.len() {
                buf[n] = 0;
                ((*(*ST).con_out).output_string)((*ST).con_out, buf.as_ptr());
                n = 0;
            }
            if c == '\n' {
                buf[n] = '\r' as u16;
                n += 1;
            }
            buf[n] = if (c as u32) < 0x10000 { c as u16 } else { '?' as u16 };
            n += 1;
        }
        buf[n] = 0;
        ((*(*ST).con_out).output_string)((*ST).con_out, buf.as_ptr());
    }
}

fn hex(v: u64) -> [u8; 18] {
    let mut b = [b'0'; 18];
    b[1] = b'x';
    for i in 0..16 {
        let d = ((v >> ((15 - i) * 4)) & 0xF) as u8;
        b[2 + i] = if d < 10 { b'0' + d } else { b'a' + d - 10 };
    }
    b
}

fn print_hex(label: &str, v: u64) {
    print(label);
    let h = hex(v);
    print(core::str::from_utf8(&h).unwrap_or("?"));
    print("\n");
}

fn dec(mut v: u64, out: &mut [u8; 20]) -> &str {
    let mut i = out.len();
    if v == 0 {
        i -= 1;
        out[i] = b'0';
    }
    while v > 0 {
        i -= 1;
        out[i] = b'0' + (v % 10) as u8;
        v /= 10;
    }
    core::str::from_utf8(&out[i..]).unwrap_or("?")
}

const SMBIOS3_GUID: Guid = Guid(0xF2FD1544, 0x9794, 0x4A2C, [0x99, 0x2E, 0xE5, 0xBB, 0xCF, 0x20, 0xE3, 0x94]);
const SMBIOS_GUID: Guid = Guid(0xEB9D2D31, 0x2D88, 0x11D3, [0x9A, 0x16, 0x00, 0x90, 0x27, 0x3F, 0xC1, 0x4D]);
const ACPI20_GUID: Guid = Guid(0x8868E871, 0xE4F1, 0x11D3, [0xBC, 0x22, 0x00, 0x80, 0xC7, 0x3C, 0x88, 0x81]);
const ACPI10_GUID: Guid = Guid(0xEB9D2D30, 0x2D88, 0x11D3, [0x9A, 0x16, 0x00, 0x90, 0x27, 0x3F, 0xC1, 0x4D]);

fn guid_eq(a: &Guid, b: &Guid) -> bool {
    a.0 == b.0 && a.1 == b.1 && a.2 == b.2 && a.3 == b.3
}

/// The physical addresses of the SMBIOS entry point (the 64-bit SMBIOS 3
/// one preferred) and the ACPI RSDP (2.0 preferred), from the system
/// table's configuration table; 0 where the firmware has none.
unsafe fn config_tables() -> (u64, u64) {
    if ST.is_null() || (*ST).tables.is_null() {
        return (0, 0);
    }
    #[repr(C)]
    struct Entry {
        guid: Guid,
        table: *mut c_void,
    }
    let (mut sm3, mut sm, mut a2, mut a1) = (0u64, 0u64, 0u64, 0u64);
    let n = (*ST).n_tables.min(256);
    let t = (*ST).tables as *const Entry;
    for i in 0..n {
        let e = &*t.add(i);
        let p = e.table as u64;
        if guid_eq(&e.guid, &SMBIOS3_GUID) {
            sm3 = p;
        } else if guid_eq(&e.guid, &SMBIOS_GUID) {
            sm = p;
        } else if guid_eq(&e.guid, &ACPI20_GUID) {
            a2 = p;
        } else if guid_eq(&e.guid, &ACPI10_GUID) {
            a1 = p;
        }
    }
    (if sm3 != 0 { sm3 } else { sm }, if a2 != 0 { a2 } else { a1 })
}

/// Show why booting stopped and keep it on screen.
fn fail(msg: &str) -> ! {
    print("\nlingboot: ");
    print(msg);
    print("\nLingOS cannot start on this machine this way. Photograph this screen.\n");
    loop {
        unsafe { asm!("hlt") };
    }
}

// ── memory ──────────────────────────────────────────────────────────────────

/// A copy of one firmware memory descriptor's useful fields.
#[derive(Clone, Copy, Default)]
struct Region {
    typ: u32,
    start: u64,
    pages: u64,
}

const MAX_REGIONS: usize = 512;
static mut REGIONS: [Region; MAX_REGIONS] = [Region { typ: 0, start: 0, pages: 0 }; MAX_REGIONS];
static mut N_REGIONS: usize = 0;
static mut MAP_BUF: *mut u8 = ptr::null_mut();
static mut MAP_CAP: usize = 0;

/// Fetch the memory map into MAP_BUF (allocated once, with room to spare) and
/// copy it into REGIONS. Returns the map key.
unsafe fn read_memory_map() -> usize {
    let get: extern "efiapi" fn(*mut usize, *mut u8, *mut usize, *mut usize, *mut u32) -> Status = bsf(BS_GET_MEMORY_MAP);
    let (mut size, mut key, mut dsize, mut dver) = (0usize, 0usize, 0usize, 0u32);
    if MAP_BUF.is_null() {
        let _ = get(&mut size, ptr::null_mut(), &mut key, &mut dsize, &mut dver);
        let alloc_pool: extern "efiapi" fn(u32, usize, *mut *mut u8) -> Status = bsf(BS_ALLOCATE_POOL);
        MAP_CAP = size + 16 * dsize.max(48) + 4096;
        if alloc_pool(LOADER_DATA, MAP_CAP, &raw mut MAP_BUF) != EFI_SUCCESS {
            fail("cannot allocate the memory map buffer");
        }
    }
    size = MAP_CAP;
    let st = get(&mut size, MAP_BUF, &mut key, &mut dsize, &mut dver);
    if st != EFI_SUCCESS {
        fail(if st == EFI_BUFFER_TOO_SMALL { "memory map grew past its buffer" } else { "GetMemoryMap failed" });
    }
    let n = (size / dsize).min(MAX_REGIONS);
    for i in 0..n {
        let d = MAP_BUF.add(i * dsize);
        REGIONS[i] = Region {
            typ: ptr::read_unaligned(d as *const u32),
            start: ptr::read_unaligned(d.add(8) as *const u64),
            pages: ptr::read_unaligned(d.add(24) as *const u64),
        };
    }
    N_REGIONS = n;
    key
}

/// Memory the kernel may own once boot services are gone.
fn usable_after_exit(t: u32) -> bool {
    // LoaderCode/Data, BootServicesCode/Data, Conventional
    matches!(t, 1 | 2 | 3 | 4 | 7)
}

/// Every byte of [lo, hi) is RAM the firmware gives up at ExitBootServices.
unsafe fn range_usable(lo: u64, hi: u64) -> Result<(), (u64, u32)> {
    let mut at = lo;
    'next: while at < hi {
        for r in &REGIONS[..N_REGIONS] {
            let end = r.start + r.pages * 4096;
            if r.start <= at && at < end {
                if !usable_after_exit(r.typ) {
                    return Err((r.start, r.typ));
                }
                at = end;
                continue 'next;
            }
        }
        return Err((at, 0xFFFF_FFFF)); // a hole in the map
    }
    Ok(())
}

fn overlaps(a0: u64, a1: u64, b0: u64, b1: u64) -> bool {
    a0 < b1 && b0 < a1
}

/// `pages` pages of loader data that do not touch [lo, hi) (the kernel's
/// future home) and end below `max`.
unsafe fn alloc_outside(pages: u64, lo: u64, hi: u64, max: u64) -> u64 {
    let alloc: extern "efiapi" fn(u32, u32, usize, *mut u64) -> Status = bsf(BS_ALLOCATE_PAGES);
    let free: extern "efiapi" fn(u64, usize) -> Status = bsf(BS_FREE_PAGES);
    let mut a = 0u64;
    if alloc(ALLOCATE_ANY_PAGES, LOADER_DATA, pages as usize, &mut a) == EFI_SUCCESS {
        if !overlaps(a, a + pages * 4096, lo, hi) && a + pages * 4096 <= max {
            return a;
        }
        free(a, pages as usize);
    }
    // place it explicitly in free RAM past the kernel's range
    read_memory_map();
    for i in 0..N_REGIONS {
        let r = REGIONS[i];
        if r.typ != 7 {
            continue;
        }
        let start = r.start.max(hi).max(0x10_0000);
        let end = r.start + r.pages * 4096;
        if start + pages * 4096 <= end && start + pages * 4096 <= max {
            let mut want = start;
            if alloc(ALLOCATE_ADDRESS, LOADER_DATA, pages as usize, &mut want) == EFI_SUCCESS {
                return want;
            }
        }
    }
    fail("no free memory outside the kernel's range");
}

// ── ELF ─────────────────────────────────────────────────────────────────────

#[derive(Clone, Copy, Default)]
struct Seg {
    off: u64,
    paddr: u64,
    filesz: u64,
    memsz: u64,
}

const MAX_SEGS: usize = 16;

unsafe fn rd16(b: *const u8, o: u64) -> u16 {
    ptr::read_unaligned(b.add(o as usize) as *const u16)
}
unsafe fn rd32(b: *const u8, o: u64) -> u32 {
    ptr::read_unaligned(b.add(o as usize) as *const u32)
}
unsafe fn rd64(b: *const u8, o: u64) -> u64 {
    ptr::read_unaligned(b.add(o as usize) as *const u64)
}

// ── the jump into the kernel ────────────────────────────────────────────────
//
// Copied to a low page and entered with rdi = 32-bit entry point, rsi = the
// Multiboot2 info, rdx = the page it runs from. It drops from long mode to
// 32-bit protected mode with paging off -- the state GRUB hands a Multiboot2
// kernel -- and jumps to the entry with EAX = magic, EBX = info.
global_asm!(
    r#"
.section .text
.set LB_GDTR, lb_gdtr - lb_tramp_start
.set LB_PM32, lb_pm32 - lb_tramp_start
.global lb_tramp_start
.global lb_tramp_end
.global lb_gdtr
.code64
lb_tramp_start:
    cli
    lgdt [rdx + LB_GDTR]
    lea rax, [rdx + LB_PM32]
    push 0x08
    push rax
    retfq
.code32
lb_pm32:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov eax, cr0
    and eax, 0x7FFFFFFF
    mov cr0, eax
    mov ecx, 0xC0000080
    rdmsr
    and eax, 0xFFFFFEFF
    wrmsr
    mov eax, 0x36D76289
    mov ebx, esi
    jmp edi
.align 8
lb_gdt:
    .quad 0
    .quad 0x00CF9A000000FFFF
    .quad 0x00CF92000000FFFF
lb_gdtr:
    .short 23
    .quad 0
lb_tramp_end:
.code64
"#
);

extern "C" {
    static lb_tramp_start: u8;
    static lb_tramp_end: u8;
    static lb_gdtr: u8;
}

// ── where we booted from ────────────────────────────────────────────────────

/// The boot command line for the kernel, from the boot partition's device
/// path: the bus kind (USB / SATA port / NVMe) and the hard-drive node's
/// partition signature (a GPT partition's unique GUID, or an MBR disk's
/// 32-bit signature). Returns its length in `out`.
unsafe fn boot_cmdline(device: Handle, out: &mut [u8; 320]) -> usize {
    let mut n = 0usize;
    let mut put = |s: &[u8], n: &mut usize| {
        for &c in s {
            if *n + 1 < out.len() {
                out[*n] = c;
                *n += 1;
            }
        }
    };
    put(b"lingboot", &mut n);
    let handle_protocol: extern "efiapi" fn(Handle, *const Guid, *mut *mut c_void) -> Status = bsf(BS_HANDLE_PROTOCOL);
    let mut dp: *mut c_void = ptr::null_mut();
    if handle_protocol(device, &DEVICE_PATH_GUID, &mut dp) != EFI_SUCCESS || dp.is_null() {
        return n;
    }
    let mut p = dp as *const u8;
    let mut kind: &[u8] = b"";
    let mut port: Option<u16> = None;
    let mut part: Option<(u8, [u8; 16])> = None;
    for _ in 0..64 {
        let (t, st) = (*p, *p.add(1));
        let len = ptr::read_unaligned(p.add(2) as *const u16) as usize;
        if t == 0x7F || len < 4 {
            break;
        }
        match (t, st) {
            (3, 5) | (3, 15) | (3, 16) => kind = b"usb",
            (3, 18) => {
                kind = b"sata";
                port = Some(ptr::read_unaligned(p.add(4) as *const u16));
            },
            (3, 23) => kind = b"nvme",
            (3, 1) => kind = b"atapi",
            (3, 2) => kind = b"scsi",
            (4, 1) if len >= 42 => {
                let mut sig = [0u8; 16];
                ptr::copy_nonoverlapping(p.add(24), sig.as_mut_ptr(), 16);
                part = Some((*p.add(41), sig));
            },
            _ => {},
        }
        p = p.add(len);
    }
    let hexd = |v: u8| if v < 10 { b'0' + v } else { b'a' + v - 10 };
    if !kind.is_empty() {
        put(b" bootdev=", &mut n);
        put(kind, &mut n);
        if let Some(pt) = port {
            let mut d = [0u8; 20];
            put(b":", &mut n);
            put(dec(pt as u64, &mut d).as_bytes(), &mut n);
        }
    }
    match part {
        Some((2, g)) => {
            put(b" bootpart=gpt:", &mut n);
            for b in g {
                put(&[hexd(b >> 4), hexd(b & 15)], &mut n);
            }
        },
        Some((1, g)) => {
            put(b" bootpart=mbr:", &mut n);
            let v = u32::from_le_bytes([g[0], g[1], g[2], g[3]]);
            for i in (0..8).rev() {
                put(&[hexd(((v >> (i * 4)) & 15) as u8)], &mut n);
            }
        },
        _ => {},
    }
    n
}

// ── entry ───────────────────────────────────────────────────────────────────

fn utf16_path(s: &str, out: &mut [u16; 64]) {
    let mut n = 0;
    for c in s.chars() {
        if n + 1 >= out.len() {
            break;
        }
        out[n] = c as u16;
        n += 1;
    }
    out[n] = 0;
}

#[no_mangle]
extern "efiapi" fn efi_main(image: Handle, st: *mut SystemTable) -> Status {
    unsafe {
        ST = st;
        let watchdog: extern "efiapi" fn(usize, u64, usize, *const u16) -> Status = bsf(BS_SET_WATCHDOG);
        watchdog(0, 0, 0, ptr::null());
        print("lingboot: LingOS UEFI loader\n");
        run(image)
    }
}

unsafe fn run(image: Handle) -> ! {
    let handle_protocol: extern "efiapi" fn(Handle, *const Guid, *mut *mut c_void) -> Status = bsf(BS_HANDLE_PROTOCOL);
    let locate_protocol: extern "efiapi" fn(*const Guid, *mut c_void, *mut *mut c_void) -> Status = bsf(BS_LOCATE_PROTOCOL);

    // 1. the kernel file, from the partition this loader came from
    let mut li: *mut c_void = ptr::null_mut();
    if handle_protocol(image, &LOADED_IMAGE_GUID, &mut li) != EFI_SUCCESS {
        fail("no LoadedImage protocol");
    }
    let li = li as *mut LoadedImage;
    let (img_lo, img_hi) = ((*li).image_base as u64, (*li).image_base as u64 + (*li).image_size);
    let mut fs: *mut c_void = ptr::null_mut();
    if handle_protocol((*li).device, &SIMPLE_FS_GUID, &mut fs) != EFI_SUCCESS {
        fail("the boot partition has no file system the firmware can read");
    }
    let fs = fs as *mut SimpleFs;
    let mut cmdline = [0u8; 320];
    let mut cmdline_len = boot_cmdline((*li).device, &mut cmdline);
    let mut root: *mut File = ptr::null_mut();
    if ((*fs).open_volume)(fs, &mut root) != EFI_SUCCESS {
        fail("cannot open the boot partition");
    }
    let mut file: *mut File = ptr::null_mut();
    let mut path = [0u16; 64];
    let mut found = false;
    for p in ["\\boot\\wm.elf", "\\BOOT\\WM.ELF", "\\lingos.elf"] {
        utf16_path(p, &mut path);
        if ((*root).open)(root, &mut file, path.as_ptr(), 1, 0) == EFI_SUCCESS {
            found = true;
            break;
        }
    }
    if !found {
        fail("\\boot\\wm.elf (the LingOS kernel) is not on the boot partition");
    }
    let mut info = [0u8; 512];
    let mut isz = info.len();
    if ((*file).get_info)(file, &FILE_INFO_GUID, &mut isz, info.as_mut_ptr()) != EFI_SUCCESS {
        fail("cannot read the kernel's size");
    }
    let fsize = ptr::read_unaligned(info.as_ptr().add(8) as *const u64);
    let mut db = [0u8; 20];
    print("lingboot: reading the kernel (");
    print(dec(fsize >> 20, &mut db));
    print(" MiB)...\n");

    // the kernel's physical span decides where nothing else may sit; read the
    // ELF header first (from a small buffer) to learn it
    let mut head = [0u8; 4096];
    let mut hn = head.len();
    if ((*file).read)(file, &mut hn, head.as_mut_ptr()) != EFI_SUCCESS || hn < 64 {
        fail("cannot read the kernel's header");
    }
    let h = head.as_ptr();
    if rd32(h, 0) != 0x464C_457F || *h.add(4) != 2 || rd16(h, 18) != 62 {
        fail("\\boot\\wm.elf is not an x86-64 ELF file");
    }
    let entry = rd64(h, 0x18);
    let phoff = rd64(h, 0x20);
    let phentsize = rd16(h, 0x36) as u64;
    let phnum = rd16(h, 0x38) as u64;
    if phoff + phentsize * phnum > hn as u64 {
        fail("the kernel's program headers are not where expected");
    }
    let mut segs = [Seg::default(); MAX_SEGS];
    let mut nseg = 0;
    let (mut lo, mut hi) = (u64::MAX, 0u64);
    for i in 0..phnum {
        let p = phoff + i * phentsize;
        if rd32(h, p) != 1 {
            continue; // PT_LOAD only
        }
        if nseg == MAX_SEGS {
            fail("too many kernel segments");
        }
        let s = Seg { off: rd64(h, p + 8), paddr: rd64(h, p + 0x18), filesz: rd64(h, p + 0x20), memsz: rd64(h, p + 0x28) };
        if s.memsz == 0 {
            continue;
        }
        lo = lo.min(s.paddr);
        hi = hi.max(s.paddr + s.memsz);
        segs[nseg] = s;
        nseg += 1;
    }
    if nseg == 0 || entry >= 1 << 32 || hi > 1 << 32 {
        fail("the kernel must load and start below 4 GiB");
    }
    let lo = lo & !0xFFF;
    let hi = (hi + 0xFFF) & !0xFFF;

    // 3a. the kernel's range must be RAM the firmware lets go of
    read_memory_map();
    if let Err((at, typ)) = range_usable(lo, hi) {
        print_hex("lingboot: kernel range starts ", lo);
        print_hex("lingboot: kernel range ends   ", hi);
        print_hex("lingboot: blocked at          ", at);
        print_hex("lingboot: by memory type      ", typ as u64);
        print("lingboot: firmware-owned memory below 1 GiB (start, pages, type):\n");
        for r in &REGIONS[..N_REGIONS] {
            if r.start < (1 << 30) && !usable_after_exit(r.typ) {
                let mut b1 = [0u8; 20];
                let mut b2 = [0u8; 20];
                let h = hex(r.start);
                print("  ");
                print(core::str::from_utf8(&h).unwrap_or("?"));
                print(" ");
                print(dec(r.pages, &mut b1));
                print(" ");
                print(dec(r.typ as u64, &mut b2));
                print("\n");
            }
        }
        fail("firmware memory sits inside the kernel's range");
    }
    if overlaps(img_lo, img_hi, lo, hi) {
        fail("the firmware loaded this loader inside the kernel's range");
    }
    let rsp: u64;
    asm!("mov {}, rsp", out(reg) rsp);
    if overlaps(rsp.saturating_sub(64 * 1024), rsp + 4096, lo, hi) {
        fail("the firmware's stack is inside the kernel's range");
    }

    // the whole file, outside the kernel's range
    let fpages = fsize.div_ceil(4096);
    let fbuf = alloc_outside(fpages, lo, hi, u64::MAX) as *mut u8;
    ptr::copy_nonoverlapping(head.as_ptr(), fbuf, hn);
    let mut got = hn as u64;
    while got < fsize {
        let mut n = ((fsize - got) as usize).min(16 << 20);
        if ((*file).read)(file, &mut n, fbuf.add(got as usize)) != EFI_SUCCESS || n == 0 {
            fail("reading the kernel failed");
        }
        got += n as u64;
    }
    ((*file).close)(file);
    for s in &segs[..nseg] {
        if s.off + s.filesz > fsize {
            fail("a kernel segment runs past the end of the file");
        }
    }

    // 2. the screen: 32-bit pixels, at most MAX_W x MAX_H (the kernel's back
    // buffer). With the monitor's EDID: its native mode when that fits, else
    // the largest mode of the same shape (a 4K panel gets 2560x1440,
    // not a stretched 2560x1600); without EDID the largest mode. The choice
    // goes to the kernel as `edid=<native WxH>@<Hz>` (its frame cap) and
    // `mode=<WxH>`.
    let mut gop: *mut c_void = ptr::null_mut();
    let mut fb = (0u64, 0u32, 0u32, 0u32, 1u32); // addr, pitch, width, height, format
    let native = monitor_native(locate_protocol);
    if locate_protocol(&GOP_GUID, ptr::null_mut(), &mut gop) == EFI_SUCCESS {
        let gop = gop as *mut Gop;
        // score: exact native > native shape > anything, then area
        let mut best: Option<(u32, (u8, u64))> = None;
        for m in 0..(*(*gop).mode).max_mode {
            let mut sz = 0usize;
            let mut mi: *mut ModeInfo = ptr::null_mut();
            if ((*gop).query_mode)(gop, m, &mut sz, &mut mi) != EFI_SUCCESS || mi.is_null() {
                continue;
            }
            let (w, hh, pf) = ((*mi).hres, (*mi).vres, (*mi).pixel_format);
            if pf > 1 || w > MAX_W || hh > MAX_H {
                continue;
            }
            let rank = match native {
                Some((nw, nh, _)) if w == nw && hh == nh => 2u8,
                Some((nw, nh, _)) if w as u64 * nh as u64 == hh as u64 * nw as u64 => 1,
                _ => 0,
            };
            let score = (rank, w as u64 * hh as u64);
            if best.map(|b| score > b.1).unwrap_or(true) {
                best = Some((m, score));
            }
        }
        if let Some((m, _)) = best {
            if (*(*gop).mode).mode != m {
                ((*gop).set_mode)(gop, m);
            }
        }
        let mode = (*gop).mode;
        let mi = (*mode).info;
        if (*mi).pixel_format <= 1 && (*mi).hres <= MAX_W && (*mi).vres <= MAX_H {
            fb = ((*mode).fb_base, (*mi).pixels_per_scanline * 4, (*mi).hres, (*mi).vres, (*mi).pixel_format);
        } else {
            print("lingboot: no linear 32-bit video mode up to 2560x1600; starting without a screen\n");
        }
    } else {
        print("lingboot: no GOP display; starting without a screen\n");
    }
    {
        let mut d = [0u8; 20];
        let mut put = |s: &[u8]| {
            for &c in s {
                if cmdline_len + 1 < cmdline.len() {
                    cmdline[cmdline_len] = c;
                    cmdline_len += 1;
                }
            }
        };
        if let Some((nw, nh, hz)) = native {
            put(b" edid=");
            put(dec(nw as u64, &mut d).as_bytes());
            put(b"x");
            put(dec(nh as u64, &mut d).as_bytes());
            put(b"@");
            put(dec(hz as u64, &mut d).as_bytes());
            // the panel's size (DPI), its top refresh and its name (Settings > Display)
            let x = &*(&raw const MONITOR_EXTRA);
            if x.mm.0 > 0 && x.mm.1 > 0 {
                put(b" edidmm=");
                put(dec(x.mm.0 as u64, &mut d).as_bytes());
                put(b"x");
                put(dec(x.mm.1 as u64, &mut d).as_bytes());
            }
            if x.max_hz > 0 {
                put(b" edidmax=");
                put(dec(x.max_hz as u64, &mut d).as_bytes());
            }
            if x.name_len > 0 {
                put(b" edidname=");
                put(&x.name[..x.name_len]);
            }
        }
        if fb.0 != 0 {
            put(b" mode=");
            put(dec(fb.2 as u64, &mut d).as_bytes());
            put(b"x");
            put(dec(fb.3 as u64, &mut d).as_bytes());
        }
        // the firmware's SMBIOS and ACPI tables (the kernel's `hwinfo` / Specs
        // read them; on UEFI they are not in the 0xF0000 BIOS segment)
        let (smbios, acpi) = config_tables();
        if smbios != 0 {
            put(b" smbios=");
            put(dec(smbios, &mut d).as_bytes());
        }
        if acpi != 0 {
            put(b" acpi=");
            put(dec(acpi, &mut d).as_bytes());
        }
    }

    // low pages for the boot information and the jump: below 1 MiB, clear of
    // what the kernel itself uses there (0x5000 / 0x6000 handoffs, 0x8000 SMP)
    read_memory_map();
    let mut low = 0u64;
    {
        let alloc: extern "efiapi" fn(u32, u32, usize, *mut u64) -> Status = bsf(BS_ALLOCATE_PAGES);
        let mut cand = 0x10000u64;
        while cand + 4 * 4096 <= 0x9F000 {
            let mut want = cand;
            if range_usable(cand, cand + 4 * 4096).is_ok() && alloc(ALLOCATE_ADDRESS, LOADER_DATA, 4, &mut want) == EFI_SUCCESS {
                low = cand;
                break;
            }
            cand += 0x1000;
        }
    }
    if low == 0 {
        low = alloc_outside(4, lo, hi, 1 << 32);
    }

    // our own identity page tables, out of the kernel's way: 0 .. max(4 GiB, RAM end)
    read_memory_map();
    let mut top = 1u64 << 32;
    for r in &REGIONS[..N_REGIONS] {
        top = top.max(r.start + r.pages * 4096);
    }
    let gbs = top.div_ceil(1 << 30).min(512);
    let pt = alloc_outside(2 + gbs, lo, hi, u64::MAX);
    ptr::write_bytes(pt as *mut u8, 0, ((2 + gbs) * 4096) as usize);
    let pml4 = pt as *mut u64;
    let pdpt = (pt + 4096) as *mut u64;
    *pml4 = (pt + 4096) | 3;
    for g in 0..gbs {
        let pd = pt + (2 + g) * 4096;
        *pdpt.add(g as usize) = pd | 3;
        for e in 0..512u64 {
            *(pd as *mut u64).add(e as usize) = ((g << 30) + (e << 21)) | 0x83; // present, writable, 2 MiB
        }
    }

    print("lingboot: starting LingOS\n");
    let stall: extern "efiapi" fn(usize) -> Status = bsf(BS_STALL);
    stall(300_000);

    // 4. exit boot services (the map key must be current)
    let exit: extern "efiapi" fn(Handle, usize) -> Status = bsf(BS_EXIT_BOOT_SERVICES);
    let mut tries = 0;
    loop {
        let key = read_memory_map();
        if exit(image, key) == EFI_SUCCESS {
            break;
        }
        tries += 1;
        if tries > 8 {
            fail("ExitBootServices kept failing");
        }
    }
    // from here on: no firmware calls, no printing

    asm!("cli", "mov cr3, {}", in(reg) pt, options(nostack));

    for s in &segs[..nseg] {
        ptr::copy(fbuf.add(s.off as usize), s.paddr as *mut u8, s.filesz as usize);
        if s.memsz > s.filesz {
            ptr::write_bytes((s.paddr + s.filesz) as *mut u8, 0, (s.memsz - s.filesz) as usize);
        }
    }

    // 5. the Multiboot2 information
    let mbi = low as *mut u8;
    let mut off = 8usize;
    let put32 = |o: usize, v: u32| ptr::write_unaligned(mbi.add(o) as *mut u32, v);
    let put64 = |o: usize, v: u64| ptr::write_unaligned(mbi.add(o) as *mut u64, v);
    if fb.0 != 0 {
        put32(off, 8);
        put32(off + 4, 38);
        put64(off + 8, fb.0);
        put32(off + 16, fb.1);
        put32(off + 20, fb.2);
        put32(off + 24, fb.3);
        *mbi.add(off + 28) = 32; // bpp
        *mbi.add(off + 29) = 1; // RGB
        put32(off + 30, 0); // reserved (u16) + start of the colour info
        // colour field positions/sizes: BGRX (0x00RRGGBB) or RGBX
        let (rp, bp) = if fb.4 == 1 { (16u8, 0u8) } else { (0u8, 16u8) };
        *mbi.add(off + 32) = rp;
        *mbi.add(off + 33) = 8;
        *mbi.add(off + 34) = 8;
        *mbi.add(off + 35) = 8;
        *mbi.add(off + 36) = bp;
        *mbi.add(off + 37) = 8;
        off += 40;
    }
    // the command line (tag 1): where this loader was started from
    put32(off, 1);
    put32(off + 4, 8 + cmdline_len as u32 + 1);
    ptr::copy_nonoverlapping(cmdline.as_ptr(), mbi.add(off + 8), cmdline_len);
    *mbi.add(off + 8 + cmdline_len) = 0;
    off = (off + 8 + cmdline_len + 1 + 7) & !7;
    // memory map: available / reserved / ACPI, adjacent runs of a kind merged
    let mm = off;
    put32(mm, 6);
    put32(mm + 8, 24);
    put32(mm + 12, 0);
    off += 16;
    let cap = low as usize + 3 * 4096 - 32; // the third page holds the jump
    let mut last: Option<(u64, u64, u32)> = None;
    let emit = |e: (u64, u64, u32), off: &mut usize| {
        if mbi as usize + *off + 24 <= cap {
            put64(*off, e.0);
            put64(*off + 8, e.1);
            put32(*off + 16, e.2);
            put32(*off + 20, 0);
            *off += 24;
        }
    };
    // the descriptors are not always sorted; walk them in address order
    let mut cursor = 0u64;
    loop {
        let mut next: Option<Region> = None;
        for r in &REGIONS[..N_REGIONS] {
            if r.start >= cursor && next.map(|n| r.start < n.start).unwrap_or(true) {
                next = Some(*r);
            }
        }
        let Some(r) = next else { break };
        cursor = r.start + 1;
        let kind = match r.typ {
            1 | 2 | 3 | 4 | 7 => 1,
            9 => 3,
            10 => 4,
            8 => 5,
            _ => 2,
        };
        let (s, l) = (r.start, r.pages * 4096);
        match last {
            Some((ls, ll, lk)) if lk == kind && ls + ll == s => last = Some((ls, ll + l, lk)),
            Some(prev) => {
                emit(prev, &mut off);
                last = Some((s, l, kind));
            },
            None => last = Some((s, l, kind)),
        }
    }
    if let Some(prev) = last {
        emit(prev, &mut off);
    }
    put32(mm + 4, (off - mm) as u32);
    off = (off + 7) & !7;
    put32(off, 0);
    put32(off + 4, 8);
    off += 8;
    put32(0, off as u32);
    put32(4, 0);

    // the jump, from the third low page
    let tramp = low + 3 * 4096;
    let t0 = &raw const lb_tramp_start as u64;
    let t1 = &raw const lb_tramp_end as u64;
    ptr::copy_nonoverlapping(t0 as *const u8, tramp as *mut u8, (t1 - t0) as usize);
    let gdtr = tramp + (&raw const lb_gdtr as u64 - t0);
    let gdt = gdtr - 24;
    ptr::write_unaligned((gdtr + 2) as *mut u64, gdt);
    asm!(
        "jmp {t}",
        t = in(reg) tramp,
        in("rdi") entry,
        in("rsi") low,
        in("rdx") tramp,
        options(noreturn)
    );
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    fail("internal error (panic)");
}
