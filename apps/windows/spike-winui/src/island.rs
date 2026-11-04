//! The island (design 7.9, Phases 3 and 5): a small borderless, topmost, non-activating window at the top centre of
//! the primary monitor, with the mascot drawn from the brand's path data and gradient and moving as
//! docs/brand/motion.md says (the listening wave and the idle breathing). Reactor opens the window and windows-canvas
//! draws the shape on every composition frame; everything about the window itself is Win32 in tray.rs.

use crate::tray;
use std::cell::{Cell, RefCell};
use std::f32::consts::TAU;
use std::sync::OnceLock;
use std::time::Instant;
use windows_canvas::{
    ColorF, DrawContext, Ellipse, GradientStop, Matrix3x2, PathBuilder, Vector2, animated_canvas,
};
use windows_reactor::*;

/// shortcut: the spike's island size and offset in DIPs; a port reads them from shared/config.
const WIDTH: f64 = 360.0;
const HEIGHT: f64 = 64.0;
const TOP: f64 = 8.0;

static START: OnceLock<Instant> = OnceLock::new();

thread_local! {
    static SENDER: RefCell<Option<LocalSender<IslandMsg>>> = const { RefCell::new(None) };
    static FRAMES: Cell<(u32, Option<Instant>)> = const { Cell::new((0, None)) };
}

/// Sends a message to the island, which lives in its own window and pump.
pub fn send(message: IslandMsg) -> bool {
    SENDER.with_borrow(|sender| sender.as_ref().is_some_and(|s| s.send(message)))
}

#[derive(Clone, PartialEq)]
pub struct IslandInput {
    pub visible: bool,
    /// Keeps the animated canvas in the tree while hidden, to measure what that costs.
    pub keep_canvas: bool,
    pub label: String,
}

pub enum IslandMsg {
    Show,
    Hide,
    Close,
}

pub struct Island {
    visible: bool,
}

impl Component for Island {
    type Input = IslandInput;
    type Message = IslandMsg;

    fn create(input: &IslandInput, context: &ComponentContext<Self>) -> Self {
        SENDER.set(Some(context.sender()));
        Island { visible: input.visible }
    }

    fn update(&mut self, message: IslandMsg, context: &ComponentContext<Self>) {
        match message {
            IslandMsg::Show => {
                self.visible = true;
                tray::show_island();
            }
            IslandMsg::Hide => {
                self.visible = false;
                tray::hide_island();
            }
            IslandMsg::Close => {
                let _ = context.window().request_close();
            }
        }
        eprintln!("island: visible={} (activations refused so far: {})", self.visible, tray::island_activations_blocked());
    }

    fn view(&self, input: &IslandInput, context: &mut ViewContext<Self>) -> View {
        context.window_title("Delia island");
        let visible = self.visible;
        context.use_effect("styled", (), move || {
            let styled = tray::style_island(WIDTH, HEIGHT, TOP);
            if visible {
                tray::show_island();
            }
            eprintln!("island: styled={styled}, shown={visible}");
            None
        });
        // Hidden, the canvas leaves the tree, so no frame is drawn and the island costs no CPU.
        let mascot: View = if self.visible || input.keep_canvas {
            animated_canvas(draw)
        } else {
            View::empty()
        };
        Grid::new()
            .background(Color::rgb(0x1E, 0x1E, 0x26))
            .columns([GridLength::Pixel(HEIGHT), GridLength::STAR])
            .children((
                Border::new().grid_column(0).padding(Thickness::uniform(4.0)).content(mascot),
                TextBlock::new()
                    .grid_column(1)
                    .text(input.label.clone())
                    .font_size(16.0)
                    .foreground(Color::rgb(0xF2, 0xEE, 0xEA))
                    .vertical_alignment(VerticalAlignment::Center),
            ))
    }
}

/// Logs the frame rate every 5 s, so the log shows whether frames are drawn.
fn count_frame() {
    let (count, since) = FRAMES.get();
    let since = since.unwrap_or_else(Instant::now);
    if since.elapsed().as_secs_f32() >= 5.0 {
        eprintln!("island: {} frames in {:.1} s", count + 1, since.elapsed().as_secs_f32());
        FRAMES.set((0, Some(Instant::now())));
    } else {
        FRAMES.set((count + 1, Some(since)));
    }
}

/// One frame of the mascot: `delia-listening-animated.svg`'s body in 128 design units, its bottom edge moving
/// ±6 units on a 1.8 s ease-in-out loop, the whole breathing 1 → 1.018 over 4.2 s, filled with the `warm` gradient.
/// shortcut: path and colours copied from shared/brand/mascot; a port reads them at build time.
fn draw(ctx: &DrawContext<'_>) -> windows_canvas::Result<()> {
    count_frame();
    let t = START.get_or_init(Instant::now).elapsed().as_secs_f32();
    let w = 6.0 * (1.0 - (TAU * t / 1.8).cos()) / 2.0;
    let breath = 1.0 + 0.018 * (1.0 - (TAU * t / 4.2).cos()) / 2.0;
    ctx.clear(ColorF::from_rgb8(0x1E, 0x1E, 0x26));
    let k = ctx.width.min(ctx.height) / 128.0;
    let (ox, oy) = ((ctx.width - 128.0 * k) / 2.0, (ctx.height - 128.0 * k) / 2.0);
    ctx.set_transform(
        &(Matrix3x2::scale_around(breath, breath, Vector2::new(64.0, 63.0))
            * Matrix3x2::scale(k, k)
            * Matrix3x2::translation(ox, oy)),
    );
    let p = Vector2::new;
    // The SVG's quadratic and smooth segments, written as the cubic Béziers Direct2D takes.
    let body = PathBuilder::new(ctx.device())?
        .begin(p(55.34, 21.0))
        .bezier_to(p(61.113, 11.0), p(66.887, 11.0), p(72.66, 21.0))
        .line_to(p(115.34, 95.0))
        .bezier_to(p(121.113, 105.0), p(118.227, 110.0), p(106.68, 110.0))
        .bezier_to(p(92.45, 110.0), p(92.45, 110.0 + w), p(78.23, 110.0 + w))
        .bezier_to(p(64.01, 110.0 + w), p(64.0, 110.0 - w), p(49.77, 110.0 - w))
        .bezier_to(p(35.54, 110.0 - w), p(35.55, 110.0), p(21.32, 110.0))
        .bezier_to(p(9.773, 110.0), p(6.887, 105.0), p(12.66, 95.0))
        .close()
        .build()?;
    let warm = ctx.create_linear_gradient(
        p(9.0, 13.0),
        p(121.0, 116.0),
        &[
            GradientStop::new(0.0, ColorF::from_rgb8(0xFF, 0x85, 0x75)),
            GradientStop::new(1.0, ColorF::from_rgb8(0xFF, 0xC4, 0x9B)),
        ],
    )?;
    ctx.fill_path(&body, &warm);
    let eye = ctx.create_solid_brush(ColorF::from_rgb8(0x25, 0x25, 0x30))?;
    ctx.fill_ellipse(&Ellipse::circle(p(48.0, 72.0), 4.5), &eye);
    ctx.fill_ellipse(&Ellipse::circle(p(80.0, 72.0), 4.5), &eye);
    Ok(())
}
