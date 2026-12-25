use relay_engine::effects::Chain;
use relay_engine::routing::{Node, Routes, Send, MAX_LATENCY};

fn node(id: u64, latency: u32, is_return: bool) -> Node {
    Node {
        id,
        latency,
        is_return,
    }
}
fn send(from: u32, to: u32, gain: f32) -> Send {
    Send { from, to, gain }
}

#[test]
fn reject_invalid_graph_before_allocating_delay_lines() {
    let nodes = [node(1, 0, false), node(2, 1, true), node(3, 0, true)];
    for edges in [
        vec![send(0, 0, 0.)],
        vec![send(1, 1, 1.)],
        vec![send(1, 2, 0.5), send(2, 1, 1.)],
        vec![send(3, 1, 0.5)],
        vec![send(1, 4, 0.5)],
        vec![send(0, 1, 1.5)],
        vec![send(0, 1, f32::NAN)],
        vec![send(0, 2, 0.5), send(0, 2, 0.25)],
    ] {
        assert!(Routes::compile(&nodes, &edges).is_none());
    }
    assert!(Routes::compile(&[node(1, MAX_LATENCY, false), nodes[1]], &[send(0, 1, 1.)]).is_none());
    assert!(Routes::compile(&[nodes[0], nodes[0]], &[]).is_none());
}

#[test]
fn align_parallel_sends_and_sum_serial_latencies() {
    // Sender 2 -> return 1 -> return 0. Sender 3 also sends directly to 0.
    let nodes = [
        node(1, 4, true),
        node(2, 2, true),
        node(3, 1, false),
        node(4, 0, false),
    ];
    let mut plan =
        Routes::compile(&nodes, &[send(2, 1, 1.), send(1, 0, 0.5), send(3, 0, 1.)]).unwrap();
    assert_eq!(plan.latency(), 7);
    let mut master = [0.; 11];
    let mut right = [0.; 11];
    plan.begin(11, false);
    for i in plan.order().to_vec() {
        let mut src = [0.; 11];
        if let Some([input, _]) = plan.input(i) {
            let delay = nodes[i].latency as usize;
            src[delay..].copy_from_slice(&input[..11 - delay]);
        } else {
            src[nodes[i].latency as usize] = 1.;
        }
        plan.mix(
            i,
            Some([&src, &src]),
            [1., 0.],
            0,
            [&mut master, &mut right],
        );
    }
    assert_eq!(master[7], 4.5);
    master[7] = 0.;
    assert_eq!(master, [0.; 11]);
    assert_eq!(right, [0.; 11]);
}

#[test]
fn delayed_dry_drains_silence_and_survives_reordering() {
    let source = node(7, 0, false);
    let latent = node(8, 3, false);
    let mut original = Routes::compile(&[source, latent], &[]).unwrap();
    let mut reordered = Routes::compile(&[latent, source], &[]).unwrap();
    for panic in [false, true] {
        let mut l = [0.; 4];
        let mut r = [0.; 4];
        original.begin(1, false);
        original.mix(
            0,
            Some([&[1.], &[-1.]]),
            [1., 1.],
            0,
            [&mut l[..1], &mut r[..1]],
        );
        reordered.inherit(&mut original);
        reordered.begin(4, panic);
        reordered.mix(1, None, [1., 1.], 0, [&mut l, &mut r]);
        let value = if panic { 0. } else { 1. };
        assert_eq!(l, [0., 0., value, 0.]);
        assert_eq!(r, [0., 0., -value, 0.]);
    }
}

#[test]
fn failed_render_and_bypass_preserve_delay_across_blocks() {
    for (ok, bypass) in [(false, false), (true, true)] {
        let mut chain = Chain::prepare([(0, bypass, 3), (1, bypass, 1)]).unwrap();
        let mut l = [1., 2., 3., 4., 5., 6., 7.];
        let mut r = [0.; 7];
        let mut a = [0.; 7];
        let mut b = [0.; 7];
        for (start, end) in [(0, 2), (2, 7)] {
            let span = start..end;
            let (flipped, failed) = chain.process(
                [&mut l[span.clone()], &mut r[span.clone()]],
                [&mut a[span.clone()], &mut b[span]],
                false,
                |_, _, [x, y]| {
                    x.fill(99.);
                    y.fill(99.);
                    ok
                },
            );
            assert!(!flipped);
            assert_eq!(failed, if ok { 0 } else { 2 });
        }
        assert_eq!(l, [0., 0., 0., 0., 1., 2., 3.]);
        assert_eq!(r, [0.; 7]);
    }
}
