//! Read-ahead for normalized, interleaved stereo f32 PCM. One disk worker
//! serves all open sources in rounds. Only setup uses a channel. The mixer
//! and transport publish page numbers directly into fixed mailboxes.
use std::{
    array,
    cell::UnsafeCell,
    fs::File,
    io,
    mem::size_of,
    os::{fd::BorrowedFd, unix::fs::FileExt},
    ptr, slice,
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::*},
        mpsc, Arc, OnceLock, Weak,
    },
    thread,
    time::Duration,
};

type Frame = [f32; 2];
const BYTES: usize = size_of::<Frame>();
const PAGE: usize = 8192;
const SLOTS: usize = 16;
const EMPTY: u32 = u32::MAX;

// There is a single publisher. Readers pin only for the duration of the
// copy. The worker invalidates the tag before checking the pins. Sequential
// consistency on this handshake ensures that either the worker observes
// the pin or the reader observes invalidation on its second tag check.
struct Page {
    tag: AtomicU32,
    readers: AtomicU32,
    used: AtomicU64,
    samples: UnsafeCell<Box<[Frame]>>,
}

// SAFETY: only publish() may mutate samples, after excluding all readers.
unsafe impl Sync for Page {}

impl Page {
    fn new() -> Self {
        Self {
            tag: AtomicU32::new(EMPTY),
            readers: AtomicU32::new(0),
            used: AtomicU64::new(0),
            samples: UnsafeCell::new(Box::default()),
        }
    }

    fn copy(&self, tag: u32, time: u64, offset: usize, l: &mut [f32], r: &mut [f32]) -> bool {
        self.readers.fetch_add(1, SeqCst);
        let present = self.tag.load(SeqCst) == tag;
        if present {
            // SAFETY: the tag is published only for full page buffers.
            // No worker can exchange it until the pin is released.
            let frames = unsafe { &*self.samples.get() };
            for (i, [a, b]) in frames[offset..offset + l.len()].iter().enumerate() {
                l[i] = *a;
                r[i] = *b;
            }
            self.used.store(time, Relaxed);
        }
        self.readers.fetch_sub(1, SeqCst);
        present
    }

    // Worker only. A pinned page can be skipped without delaying other streams.
    fn publish(&self, tag: u32, time: u64, buffer: &mut Box<[Frame]>) -> bool {
        let old = self.tag.swap(EMPTY, SeqCst);
        if self.readers.load(SeqCst) != 0 {
            self.tag.store(old, SeqCst);
            return false;
        }
        // SAFETY: exclusive worker and no readers, see above.
        unsafe { std::mem::swap(&mut *self.samples.get(), buffer) };
        self.used.store(time, Relaxed);
        self.tag.store(tag, SeqCst);
        true
    }
}

struct Stream {
    file: File,
    offset: u64,
    frames: usize,
    pages: [Page; SLOTS],
    requests: [AtomicU32; SLOTS],
    clock: AtomicU64,
    misses: AtomicU64,
    failed: AtomicBool,
}

impl Stream {
    fn new(file: File, offset: u64, frames: u32) -> Option<Self> {
        let size = u64::from(frames) * BYTES as u64;
        if frames == 0 || offset.checked_add(size)? > file.metadata().ok()?.len() {
            return None;
        }
        Some(Self {
            file,
            offset,
            frames: frames as usize,
            pages: array::from_fn(|_| Page::new()),
            requests: array::from_fn(|_| AtomicU32::new(EMPTY)),
            clock: AtomicU64::new(1),
            failed: AtomicBool::new(false),
            misses: AtomicU64::new(0),
        })
    }

    fn find(&self, tag: u32) -> Option<&Page> {
        self.pages.iter().find(|page| page.tag.load(Acquire) == tag)
    }

    fn request(&self, tag: u32) {
        if tag as usize * PAGE >= self.frames {
            return;
        }
        if let Some(page) = self.find(tag) {
            page.used.store(self.clock.fetch_add(1, Relaxed), Relaxed);
            return;
        }
        // Coalesce overlapping hints. A saturated mailbox is retried by the
        // next prefetch or render call. Neither consumer waits for the disk.
        for slot in &self.requests {
            let queued = slot.load(Relaxed);
            if queued == tag
                || (queued == EMPTY && slot.compare_exchange(EMPTY, tag, Relaxed, Relaxed).is_ok())
            {
                return;
            }
        }
    }

    fn prefetch(&self, start: usize) {
        let page = (start / PAGE) as u32;
        for i in 0..=2 {
            self.request(page + i);
        }
    }

    fn ready(&self, start: usize, count: usize) -> bool {
        start + count <= self.frames
            && !self.failed.load(Relaxed)
            && (count == 0
                || (start / PAGE..=(start + count - 1) / PAGE)
                    .all(|tag| self.find(tag as u32).is_some()))
    }

    fn read(&self, start: usize, left: &mut [f32], right: &mut [f32]) -> bool {
        let n = left.len().min(self.frames.saturating_sub(start));
        let mut done = 0;
        let mut hit = true;
        while done < n {
            let tag = ((start + done) / PAGE) as u32;
            let offset = (start + done) % PAGE;
            let end = done + (n - done).min(PAGE - offset);
            let l = &mut left[done..end];
            let r = &mut right[done..end];
            if !self
                .find(tag)
                .is_some_and(|p| p.copy(tag, self.clock.fetch_add(1, Relaxed), offset, l, r))
            {
                hit = false;
                l.fill(0.);
                r.fill(0.);
                self.request(tag);
            }
            done = end;
        }
        if !hit {
            self.misses.fetch_add(1, Relaxed);
        }
        if n > 0 {
            let last = ((start + n - 1) / PAGE) as u32;
            self.request(last + 1);
            self.request(last + 2);
        }
        left[n..].fill(0.);
        right[n..].fill(0.);
        hit && n == left.len()
    }

    fn load(&self, tag: u32, buffer: &mut Box<[Frame]>) -> io::Result<bool> {
        let start = tag as usize * PAGE;
        if buffer.is_empty() {
            *buffer = vec![[0.; 2]; PAGE].into_boxed_slice();
        }
        let n = (self.frames - start).min(PAGE);
        // SAFETY: little-endian f32 accepts every bit pattern, [f32;2] has
        // no padding, and this unpublished scratch belongs to one worker.
        let bytes = unsafe { slice::from_raw_parts_mut(buffer.as_mut_ptr().cast(), n * BYTES) };
        self.file
            .read_exact_at(bytes, self.offset + (start * BYTES) as u64)?;
        let victim = self
            .pages
            .iter()
            .filter(|p| p.readers.load(Relaxed) == 0)
            .min_by_key(|p| p.used.load(Relaxed));
        Ok(victim.is_some_and(|p| p.publish(tag, self.clock.fetch_add(1, Relaxed), buffer)))
    }

    // Service at most one page per stream per round. Leave the request
    // visible during the read so concurrent callbacks don't queue duplicates.
    fn service(&self, buffer: &mut Box<[Frame]>) -> bool {
        if self.failed.load(Relaxed) {
            return false;
        }
        for slot in &self.requests {
            let tag = slot.load(Relaxed);
            if tag == EMPTY {
                continue;
            }
            let missing = self.find(tag).is_none();
            if missing {
                match self.load(tag, buffer) {
                    Ok(true) => (),
                    Ok(false) => return false, // keep the pending request
                    Err(_) => self.failed.store(true, Release),
                }
            }
            slot.store(EMPTY, Relaxed);
            if missing {
                return true;
            }
        }
        false
    }
}

fn register(stream: &Arc<Stream>) -> bool {
    static WORKER: OnceLock<Option<mpsc::Sender<Weak<Stream>>>> = OnceLock::new();
    let worker = WORKER.get_or_init(|| {
        let (send, recv) = mpsc::channel();
        thread::Builder::new()
            .name("Relay PCM".into())
            .spawn(move || worker_loop(recv))
            .ok()?;
        Some(send)
    });
    worker
        .as_ref()
        .is_some_and(|w| w.send(Arc::downgrade(stream)).is_ok())
}

fn worker_loop(recv: mpsc::Receiver<Weak<Stream>>) {
    let mut streams = Vec::new();
    let mut buffer = Box::default();
    while let Ok(first) = recv.recv() {
        streams.push(first);
        while !streams.is_empty() {
            streams.extend(recv.try_iter());
            let mut busy = false;
            streams.retain(|weak| {
                let Some(stream) = weak.upgrade() else {
                    return false;
                };
                busy |= stream.service(&mut buffer);
                true
            });
            if !busy {
                thread::sleep(Duration::from_millis(2));
            }
        }
    }
}

/// # Safety
/// fd must remain open for this call. The client retains ownership of fd.
/// The returned handle must stay alive until every render reader retires.
#[no_mangle]
unsafe extern "C" fn relay_stream_open(fd: i32, offset: u64, frames: u32) -> *const Stream {
    if fd < 0 {
        return ptr::null();
    }
    let Ok(owned) = unsafe { BorrowedFd::borrow_raw(fd) }.try_clone_to_owned() else {
        return ptr::null();
    };
    let Some(source) = Stream::new(File::from(owned), offset, frames) else {
        return ptr::null();
    };
    let stream = Arc::new(source);
    stream.prefetch(0);
    if !register(&stream) {
        return ptr::null();
    }
    Arc::into_raw(stream)
}

#[no_mangle]
unsafe extern "C" fn relay_stream_close(stream: *const Stream) {
    if !stream.is_null() {
        // SAFETY: paired with one successful open, once all consumers retire.
        drop(unsafe { Arc::from_raw(stream) });
    }
}

#[no_mangle]
extern "C" fn relay_stream_prefetch(stream: &Stream, start: u32) {
    stream.prefetch(start as usize);
}
#[no_mangle]
extern "C" fn relay_stream_ready(stream: &Stream, start: u32, count: u32) -> bool {
    stream.ready(start as usize, count as usize)
}
#[no_mangle]
extern "C" fn relay_stream_misses(stream: &Stream) -> u64 {
    stream.misses.load(Relaxed)
}
#[no_mangle]
extern "C" fn relay_stream_failed(stream: &Stream) -> bool {
    stream.failed.load(Acquire)
}
#[no_mangle]
extern "C" fn relay_stream_storage(stream: &Stream) -> usize {
    size_of::<Stream>() + stream.frames.div_ceil(PAGE).min(SLOTS) * PAGE * BYTES
}

#[no_mangle]
unsafe extern "C" fn relay_stream_read(
    stream: Option<&Stream>,
    start: u32,
    left: *mut f32,
    right: *mut f32,
    count: u32,
) -> bool {
    if count == 0 {
        return true;
    }
    // SAFETY: host lends two disjoint writable output planes for this call.
    let l = unsafe { slice::from_raw_parts_mut(left, count as usize) };
    let r = unsafe { slice::from_raw_parts_mut(right, count as usize) };
    if let Some(source) = stream {
        source.read(start as usize, l, r)
    } else {
        l.fill(0.);
        r.fill(0.);
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        fs::{self, OpenOptions},
        io::Write,
        os::fd::AsRawFd,
        time::Instant,
    };

    const OFFSET: u64 = 58;
    const FRAMES: usize = PAGE * 27 + 17;

    fn file() -> File {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let path = std::env::temp_dir().join(format!(
            "relay-pcm-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Relaxed)
        ));
        let mut file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .open(&path)
            .unwrap();
        fs::remove_file(path).unwrap();
        file.write_all(&[0; OFFSET as usize]).unwrap();
        let mut data = Vec::with_capacity(FRAMES * BYTES);
        for i in 1..=FRAMES {
            data.extend_from_slice(&(i as f32).to_le_bytes());
            data.extend_from_slice(&(-(i as f32)).to_le_bytes());
        }
        file.write_all(&data).unwrap();
        file
    }
    fn flush(s: &Stream) {
        let mut buf = Box::default();
        while s.service(&mut buf) {}
    }

    #[test]
    fn miss_then_partial_hit_and_eof() {
        let s = Stream::new(file(), OFFSET, FRAMES as u32).unwrap();
        let (mut l, mut r) = ([1.; 4], [1.; 4]);
        assert!(!s.read(0, &mut l, &mut r));
        assert_eq!(l, [0.; 4]);
        assert_eq!(r, [0.; 4]);
        flush(&s);
        assert!(s.ready(0, 3 * PAGE));
        let at = 3 * PAGE - 2;
        assert!(!s.read(at, &mut l, &mut r));
        assert_eq!(l, [(at + 1) as f32, (at + 2) as f32, 0., 0.]);
        flush(&s);
        assert!(s.read(at, &mut l, &mut r));
        assert_eq!(r[3], -((at + 4) as f32));
        s.prefetch(FRAMES - 1);
        flush(&s);
        assert!(!s.read(FRAMES - 1, &mut l, &mut r));
        assert_eq!(l, [FRAMES as f32, 0., 0., 0.]);
        assert_eq!(relay_stream_misses(&s), 2);
    }

    #[test]
    fn refuses_short_files_and_surfaces_late_truncation() {
        assert!(Stream::new(file(), OFFSET + 1, FRAMES as u32).is_none());
        let s = Stream::new(file(), OFFSET, FRAMES as u32).unwrap();
        s.file.set_len(0).unwrap();
        s.prefetch(0);
        flush(&s);
        assert!(relay_stream_failed(&s));
        assert!(!s.ready(0, 1));
    }

    #[test]
    fn independent_cursors_survive_seek_and_descriptor_close() {
        let f = file();
        let raw = unsafe { relay_stream_open(f.as_raw_fd(), OFFSET, FRAMES as u32) };
        drop(f);
        assert!(!raw.is_null());
        let s = unsafe { &*raw };
        let until = Instant::now() + Duration::from_secs(5);
        for base in [0, 5, 13, 9, 0, 6] {
            let starts = [base * PAGE + 7, 21 * PAGE + 7];
            for i in starts {
                s.prefetch(i);
            }
            for i in starts {
                while !s.ready(i, PAGE) {
                    assert!(
                        Instant::now() < until,
                        "base {base} at {i} cache {:?}",
                        s.pages.each_ref().map(|p| p.tag.load(Relaxed))
                    );
                    thread::sleep(Duration::from_millis(1));
                }
                let (mut l, mut r) = ([0.; PAGE], [0.; PAGE]);
                assert!(s.read(i, &mut l, &mut r));
                for j in 0..PAGE {
                    assert_eq!(l[j], (i + j + 1) as f32);
                    assert_eq!(r[j], -l[j]);
                }
            }
        }
        assert_eq!(relay_stream_misses(s), 0);
        unsafe { relay_stream_close(raw) };
    }

    #[test]
    fn pending_request_survives_all_slots_pinned() {
        let s = Stream::new(file(), OFFSET, FRAMES as u32).unwrap();
        let mut buffer = Box::default();
        for page in &s.pages {
            page.readers.store(1, SeqCst);
        }
        s.request(0);
        assert!(!s.service(&mut buffer));
        assert!(!s.ready(0, 1));
        s.pages[5].readers.store(0, SeqCst);
        assert!(s.service(&mut buffer));
        assert!(s.ready(0, 1));
    }

    #[test]
    fn concurrent_eviction_never_tears_a_page() {
        let s = Stream::new(file(), OFFSET, FRAMES as u32).unwrap();
        s.prefetch(0);
        flush(&s);
        thread::scope(|scope| {
            for k in 0..4 {
                let source = &s;
                scope.spawn(move || {
                    let (mut l, mut r) = ([0.; 64], [0.; 64]);
                    for i in 0..5000 {
                        let at = (i + k * 7) % 27 * PAGE;
                        source.prefetch(at);
                        if source.read(at, &mut l, &mut r) {
                            for j in 0..l.len() {
                                assert_eq!(l[j], (at + j + 1) as f32);
                                assert_eq!(r[j], -l[j]);
                            }
                        } else {
                            assert_eq!(l, [0.; 64]);
                            assert_eq!(r, [0.; 64]);
                        }
                    }
                });
            }
            let mut buffer = Box::default();
            for i in 0..500 {
                s.prefetch(i % 27 * PAGE);
                s.service(&mut buffer);
            }
        });
        assert!(!relay_stream_failed(&s));
    }
}
