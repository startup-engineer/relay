//! Single-producer stereo recording. Only the worker owns the file. A failed
//! take never appears under the requested name, even on an exclusive-create race.
use std::ffi::{c_char, CStr, OsStr};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Seek, Write};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::slice;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::*};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::Duration;

const CAPACITY: u64 = 1 << 17;
const MAX_FRAMES: u64 = u32::MAX as u64;
const HEADER: usize = 94;
struct Ring {
    samples: Box<[AtomicU64]>,
    produced: AtomicU64,
    consumed: AtomicU64,
    failed: AtomicBool,
    closed: AtomicBool,
    cancelled: AtomicBool,
}

impl Ring {
    fn new() -> Self {
        Self {
            samples: (0..CAPACITY).map(|_| AtomicU64::new(0)).collect(),
            produced: AtomicU64::new(0),
            consumed: AtomicU64::new(0),
            failed: AtomicBool::new(false),
            closed: AtomicBool::new(false),
            cancelled: AtomicBool::new(false),
        }
    }

    fn push(&self, left: &[f32], right: &[f32]) -> bool {
        if self.failed.load(Relaxed) {
            return false;
        }
        let start = self.produced.load(Relaxed);
        let end = start + left.len() as u64;
        if end > MAX_FRAMES || end > self.consumed.load(Acquire) + CAPACITY {
            self.failed.store(true, Release);
            return false;
        }
        for (i, (&l, &r)) in left.iter().zip(right).enumerate() {
            let stereo = u64::from(l.to_bits()) | (u64::from(r.to_bits()) << 32);
            self.samples[(start + i as u64) as usize % CAPACITY as usize].store(stereo, Relaxed);
        }
        // One publication per complete block. The callback never signals or
        // waits for the consumer, even on shutdown or disk failure.
        self.produced.store(end, Release);
        true
    }

    fn drain(&self, out: &mut impl Write) -> io::Result<()> {
        let mut bytes = [0; 32768];
        let mut at = 0;
        loop {
            let done = self.closed.load(Acquire);
            if self.cancelled.load(Relaxed) {
                return Ok(());
            }
            let available = self.produced.load(Acquire) - at;
            if available == 0 {
                if done {
                    return Ok(());
                }
                thread::sleep(Duration::from_millis(3));
                continue;
            }
            let n = (available as usize).min(bytes.len() / 8);
            for dst in bytes[..n * 8].chunks_exact_mut(8) {
                let frame = self.samples[(at % CAPACITY) as usize].load(Relaxed);
                dst.copy_from_slice(&frame.to_le_bytes());
                at += 1;
            }
            out.write_all(&bytes[..n * 8])?;
            self.consumed.store(at, Release);
        }
    }
}

// IEEE float, stereo, WAVEFORMATEX with an empty extension and a fact chunk.
// Reserve the ds64 footprint before writing the first frame. Finalization
// upgrades only oversized takes to RF64 without moving any sample data.
fn header(hz: u32, frames: u32) -> [u8; HEADER] {
    let mut h = [0; HEADER];
    let data = u64::from(frames) * 8;
    let riff = data + HEADER as u64 - 8;
    let large = riff > u64::from(u32::MAX);
    let size = |n: u64| if large { u32::MAX } else { n as u32 };
    h[..4].copy_from_slice(if large { b"RF64" } else { b"RIFF" });
    h[4..8].copy_from_slice(&size(riff).to_le_bytes());
    h[8..12].copy_from_slice(b"WAVE");
    h[12..16].copy_from_slice(if large { b"ds64" } else { b"JUNK" });
    h[16..20].copy_from_slice(&28u32.to_le_bytes());
    if large {
        h[20..28].copy_from_slice(&riff.to_le_bytes());
        h[28..36].copy_from_slice(&data.to_le_bytes());
        h[36..44].copy_from_slice(&u64::from(frames).to_le_bytes());
    }
    h[48..52].copy_from_slice(b"fmt ");
    h[52..60].copy_from_slice(&[18, 0, 0, 0, 3, 0, 2, 0]);
    h[60..64].copy_from_slice(&hz.to_le_bytes());
    h[64..68].copy_from_slice(&(hz * 8).to_le_bytes());
    h[68..72].copy_from_slice(&[8, 0, 32, 0]);
    h[74..78].copy_from_slice(b"fact");
    h[78..82].copy_from_slice(&4u32.to_le_bytes());
    h[82..86].copy_from_slice(&frames.to_le_bytes());
    h[86..90].copy_from_slice(b"data");
    h[90..94].copy_from_slice(&size(data).to_le_bytes());
    h
}

struct Writer {
    ring: Arc<Ring>,
    worker: JoinHandle<File>,
    output: PathBuf,
    partial: PathBuf,
    hz: u32,
}

impl Writer {
    fn start(path: &Path, hz: u32) -> io::Result<Self> {
        if !(8000..=192000).contains(&hz) || path.try_exists()? {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let mut temp = path.as_os_str().to_owned();
        temp.push(".partial");
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp)?;
        let ring = Arc::new(Ring::new());
        let queue = ring.clone();
        let worker = thread::Builder::new()
            .name("audio writer".into())
            .spawn(move || {
                if file
                    .write_all(&header(hz, 0))
                    .and_then(|_| queue.drain(&mut file))
                    .is_err()
                {
                    queue.failed.store(true, Release);
                }
                file
            });
        if worker.is_err() {
            let _ = fs::remove_file(&temp);
        }
        Ok(Self {
            ring,
            worker: worker?,
            output: path.to_owned(),
            partial: temp.into(),
            hz,
        })
    }

    fn close(self, cancel: bool) -> io::Result<bool> {
        self.ring.cancelled.store(cancel, Relaxed);
        self.ring.closed.store(true, Release);
        let mut file = self
            .worker
            .join()
            .map_err(|_| io::Error::other("Audio writer exited"))?;
        let count = self.ring.consumed.load(Acquire);
        if cancel || count == 0 {
            fs::remove_file(self.partial)?;
            return Ok(false);
        }
        // Keep the valid prefix on overflow or a late write failure.
        file.set_len(HEADER as u64 + count * 8)?;
        file.rewind()?;
        file.write_all(&header(self.hz, count as u32))?;
        file.sync_all()?;
        drop(file);
        if self.ring.failed.load(Acquire) {
            return Ok(false);
        }
        // A rename could replace an existing take created since start.
        fs::hard_link(&self.partial, self.output)?;
        let _ = fs::remove_file(self.partial);
        Ok(true)
    }
}

// SAFETY: The host owns the unique handle, calls push only from the render
// thread with two valid n-frame planes and retires it before closing once.
#[no_mangle]
unsafe extern "C" fn relay_writer_start(path: *const c_char, hz: u32) -> *mut Writer {
    if path.is_null() {
        return std::ptr::null_mut();
    }
    let bytes = unsafe { CStr::from_ptr(path) }.to_bytes();
    Writer::start(Path::new(OsStr::from_bytes(bytes)), hz)
        .map(|w| Box::into_raw(Box::new(w)))
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
unsafe extern "C" fn relay_writer_push(
    w: *const Writer,
    l: *const f32,
    r: *const f32,
    n: u32,
) -> bool {
    let ring = &unsafe { &*w }.ring;
    if l.is_null() || r.is_null() || n as u64 > CAPACITY {
        ring.failed.store(true, Release);
        return false;
    }
    unsafe {
        ring.push(
            slice::from_raw_parts(l, n as usize),
            slice::from_raw_parts(r, n as usize),
        )
    }
}

#[no_mangle]
unsafe extern "C" fn relay_writer_frames(w: *const Writer) -> u64 {
    unsafe { &*w }.ring.produced.load(Acquire)
}

#[no_mangle]
unsafe extern "C" fn relay_writer_failed(w: *const Writer) -> bool {
    unsafe { &*w }.ring.failed.load(Acquire)
}

#[no_mangle]
unsafe extern "C" fn relay_writer_close(w: *mut Writer, cancel: bool) -> bool {
    unsafe { Box::from_raw(w) }.close(cancel).unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Take(PathBuf);

    impl Take {
        fn new(name: &str) -> Self {
            let dir =
                std::env::temp_dir().join(format!("relay-writer-{}-{name}", std::process::id()));
            fs::create_dir(&dir).unwrap();
            Self(dir.join("take.wav"))
        }
    }
    impl Drop for Take {
        fn drop(&mut self) {
            fs::remove_dir_all(self.0.parent().unwrap()).unwrap();
        }
    }

    #[test]
    fn rf64_starts_when_riff_size_overflows() {
        let limit = (u32::MAX - (HEADER as u32 - 8)) / 8;
        let small = header(192000, limit);
        assert_eq!(&small[..4], b"RIFF");
        assert_eq!(&small[12..16], b"JUNK");
        for frames in [limit + 1, 192000 * 3600] {
            let big = header(192000, frames);
            let data = u64::from(frames) * 8;
            assert_eq!(&big[..4], b"RF64");
            assert_eq!(&big[12..16], b"ds64");
            assert_eq!(&big[4..8], &[255; 4]);
            assert_eq!(&big[90..94], &[255; 4]);
            assert_eq!(&big[20..28], &(data + 86).to_le_bytes());
            assert_eq!(&big[28..36], &data.to_le_bytes());
            assert_eq!(&big[36..44], &u64::from(frames).to_le_bytes());
        }
    }

    #[test]
    fn stereo_impulse_keeps_position_across_ring_wraps() {
        let take = Take::new("wrap");
        let writer = Writer::start(&take.0, 48000).unwrap();
        let mut left = [0f32; 512];
        let mut right = left;
        left[17] = 0.25;
        right[28] = -1.25;
        let mut blocks = 0;
        for _ in 0..3 {
            for _ in 0..180 {
                assert!(writer.ring.push(&left, &right));
                blocks += 1;
            }
            for _ in 0..1000 {
                if writer.ring.consumed.load(Acquire) == blocks * 512 {
                    break;
                }
                thread::sleep(Duration::from_millis(1));
            }
        }
        assert!(!take.0.exists());
        assert!(writer.close(false).unwrap());
        let bytes = fs::read(&take.0).unwrap();
        assert_eq!(bytes.len(), HEADER + blocks as usize * 512 * 8);
        assert_eq!(&bytes[..HEADER], &header(48000, blocks as u32 * 512));
        for chunk in bytes[HEADER..].chunks_exact(512 * 8) {
            for (i, pair) in chunk.chunks_exact(8).enumerate() {
                assert_eq!(&pair[..4], &left[i].to_le_bytes());
                assert_eq!(&pair[4..], &right[i].to_le_bytes());
            }
        }
    }

    #[test]
    fn collision_never_replaces_existing_files() {
        let take = Take::new("collision");
        let writer = Writer::start(&take.0, 44100).unwrap();
        assert!(Writer::start(&take.0, 44100).is_err());
        assert!(writer.ring.push(&[1.], &[2.]));
        fs::write(&take.0, b"existing").unwrap();
        assert!(writer.close(false).is_err());
        assert!(Writer::start(&take.0, 44100).is_err());
        assert_eq!(fs::read(&take.0).unwrap(), b"existing");
        assert_eq!(
            fs::read(take.0.with_extension("wav.partial"))
                .unwrap()
                .len(),
            HEADER + 8
        );
    }

    #[test]
    fn cancel_empty_or_invalid_path_leaves_no_media() {
        let take = Take::new("cancel");
        assert!(Writer::start(&take.0.join("missing"), 44100).is_err());
        for cancel in [true, false] {
            let writer = Writer::start(&take.0, 44100).unwrap();
            if cancel {
                assert!(writer.ring.push(&[1.], &[2.]));
            }
            assert!(!writer.close(cancel).unwrap());
            assert!(!take.0.exists());
            assert!(!take.0.with_extension("wav.partial").exists());
        }
    }

    #[test]
    fn overflow_is_sticky_and_preserves_only_the_valid_prefix() {
        let take = Take::new("overflow");
        let writer = Writer::start(&take.0, 44100).unwrap();
        assert!(writer.ring.push(&[1.], &[2.]));
        let too_large = vec![0.; CAPACITY as usize + 1];
        assert!(!writer.ring.push(&too_large, &too_large));
        assert!(!writer.ring.push(&[1.], &[2.]));
        assert!(!writer.close(false).unwrap());
        assert!(!take.0.exists());
        assert_eq!(
            fs::read(take.0.with_extension("wav.partial"))
                .unwrap()
                .len(),
            HEADER + 8
        );
    }

    #[test]
    fn failed_disk_write_never_acknowledges_a_partial_frame() {
        let ring = Ring::new();
        assert!(ring.push(&[1.], &[2.]));
        assert!(ring.drain(&mut &mut [0u8; 7][..]).is_err());
        assert_eq!(ring.consumed.load(Acquire), 0);
    }
}
