//! The grid panel repeats while the primary button is down. egui releases
//! the click candidate after 0.8 s, before the first repeat at 1 s.
use eframe::egui::{Response, Ui};
use std::time::Duration;

#[derive(Clone, Copy, Default)]
struct Press {
    next: f64,
}

/// 10 units for each repeat, 1 for release inside the button. Track the
/// original press explicitly so a drag from a neighbouring button cannot
/// start a repeat. Request a wakeup at the next tick instead of polling.
pub(crate) fn steps(ui: &Ui, resp: &Response) -> i64 {
    let (now, pressed, down, released) = ui.input(|i| {
        (
            i.time,
            i.pointer.primary_pressed(),
            i.pointer.primary_down(),
            i.pointer.primary_released(),
        )
    });
    if !down && !released {
        return i64::from(resp.clicked());
    }
    let id = resp.id.with("grid-repeat");
    let inside = resp.contains_pointer() && resp.enabled();
    if pressed {
        ui.ctx().data_mut(|d| {
            d.remove::<Press>(id);
            if resp.is_pointer_button_down_on() && inside {
                d.insert_temp(id, Press { next: now + 1. });
            }
        });
    }
    if released {
        let owned = ui.ctx().data_mut(|d| d.remove_temp::<Press>(id)).is_some();
        return i64::from(resp.clicked() || (owned && inside));
    }
    let Some(mut press) = ui.ctx().data(|d| d.get_temp::<Press>(id)) else {
        return 0;
    };
    if !inside {
        return 0;
    }
    let repeat = now >= press.next;
    if repeat {
        press.next = now + 0.1;
        ui.ctx().data_mut(|d| d.insert_temp(id, press));
    }
    ui.ctx()
        .request_repaint_after(Duration::from_secs_f64(press.next - now));
    if repeat {
        10
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use eframe::egui::{self, pos2, Event, PointerButton};

    #[test]
    fn repeats_after_one_second_and_releases_only_over_the_original_button() {
        let ctx = egui::Context::default();
        let frame = |time, x, click: Option<bool>| {
            let mut raw = egui::RawInput {
                time: Some(time),
                ..Default::default()
            };
            let pos = pos2(x, 28.);
            raw.events.push(Event::PointerMoved(pos));
            if let Some(pressed) = click {
                raw.events.push(Event::PointerButton {
                    pos,
                    pressed,
                    button: PointerButton::Primary,
                    modifiers: Default::default(),
                });
            }
            let mut step = 0;
            let _ = ctx.run(raw, |ctx| {
                egui::CentralPanel::default().show(ctx, |ui| {
                    let r = egui::Rect::from_min_max(pos2(10., 10.), pos2(50., 50.));
                    let button = ui.interact(r, ui.id().with("move"), egui::Sense::click());
                    step = steps(ui, &button);
                });
            });
            step
        };
        assert_eq!(frame(0., 20., None), 0);
        assert_eq!(frame(0.1, 20., Some(true)), 0);
        assert_eq!(frame(0.2, 20., Some(false)), 1);
        assert_eq!(frame(1., 20., Some(true)), 0);
        assert_eq!(frame(1.98, 20., None), 0);
        assert_eq!(frame(2., 20., None), 10);
        assert_eq!(frame(2.09, 20., None), 0);
        assert_eq!(frame(2.11, 20., None), 10);
        assert_eq!(frame(2.12, 20., Some(false)), 1);
        assert_eq!(frame(3., 20., Some(true)), 0);
        assert_eq!(frame(4.1, 80., None), 0);
        assert_eq!(frame(4.2, 80., Some(false)), 0);
        assert_eq!(frame(5., 80., Some(true)), 0);
        assert_eq!(frame(6.2, 20., None), 0);
        assert_eq!(frame(6.3, 20., Some(false)), 0);
    }
}
