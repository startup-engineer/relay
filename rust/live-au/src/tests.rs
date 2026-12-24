use super::*;

#[derive(Default)]
struct Device {
    mode: u32,
    input: [u32; 4],
    samples: [f32; 4],
}

#[allow(non_snake_case)]
pub(super) unsafe fn MusicDeviceMIDIEvent(
    unit: *mut c_void,
    status: u32,
    key: u32,
    value: u32,
    offset: u32,
) -> i32 {
    unsafe { (*unit.cast::<Device>()).input = [status, key, value, offset] };
    -12
}

#[allow(non_snake_case)]
pub(super) unsafe fn AudioUnitRender(
    unit: *mut c_void,
    flags: *mut u32,
    _ts: *const c_void,
    bus: u32,
    frames: u32,
    io: *mut Stereo,
) -> i32 {
    let device = unsafe { &mut *unit.cast::<Device>() };
    let io = unsafe { &mut *io };
    assert_eq!((bus, frames, io.count), (0, 4, 2));
    match device.mode {
        0 => io.buffers[1].data = device.samples.as_mut_ptr(),
        1 => io.buffers[1].data = ptr::null_mut(),
        2 => io.buffers[0].bytes = 15,
        3 => io.buffers[0].channels = 2,
        4 => io.count = 1,
        5 => return -12,
        6 => return 1,
        7 => unsafe { *flags = SILENT },
        _ => unreachable!(),
    }
    0
}

#[test]
fn validate_before_reading_plugin_output() {
    let mut d = Device {
        samples: [1., 2., 3., 4.],
        ..Device::default()
    };
    let ts = [0u64; 8];
    for (mode, expected) in [0, PARAM, PARAM, PARAM, PARAM, -12, -1, 1]
        .into_iter()
        .enumerate()
    {
        d.mode = mode as u32;
        let mut left = [0.; 4];
        let mut right = [0.; 4];
        let status = unsafe {
            relay_au_render(
                ptr::from_mut(&mut d).cast(),
                ts.as_ptr().cast(),
                4,
                left.as_mut_ptr(),
                right.as_mut_ptr(),
            )
        };
        assert_eq!(status, expected);
        assert_eq!(right, if mode == 0 { d.samples } else { [0.; 4] });
    }
}

#[test]
fn forwards_midi_fields_and_failure() {
    let mut d = Device::default();
    let unit = ptr::from_mut(&mut d).cast();
    assert_eq!(unsafe { relay_au_midi(unit, 0xbf, 66, 127, 511) }, -12);
    assert_eq!(unsafe { relay_au_midi(unit, 0xbf, 66, 127, 8192) }, PARAM);
    assert_eq!(unsafe { relay_au_midi(unit, 0xbf, 128, 0, 0) }, PARAM);
    assert_eq!(unsafe { relay_au_midi(unit, 0x7f, 0, 0, 0) }, PARAM);
    assert_eq!(d.input, [0xbf, 66, 127, 511]);
}
