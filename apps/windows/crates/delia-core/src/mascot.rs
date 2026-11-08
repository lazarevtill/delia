// Spec: docs/brand/identity.md
//! A small reader of the mascot SVGs, as the Mac's `MascotArt` reads them: absolute path data (M L H V C S Q Z),
//! circles, gradient stops and one group transform. It reads only what the brand files use; anything else is an error,
//! never a guess. `body_with_wave` lays the listening wave on her body.

use std::collections::HashMap;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PathCommand {
    Move(Point),
    Line(Point),
    Quad {
        control: Point,
        to: Point,
    },
    Cubic {
        control1: Point,
        control2: Point,
        to: Point,
    },
    Close,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Circle {
    pub center: Point,
    pub radius: f64,
    pub fill: Option<String>,
    pub opacity: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Stop {
    pub offset: f64,
    pub color: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Path {
    pub id: Option<String>,
    pub class: Option<String>,
    pub commands: Vec<PathCommand>,
    pub fill: Option<String>,
    pub stroke: Option<String>,
    pub stroke_width: Option<f64>,
}

/// A translate, then a scale: the one group transform the brand files use.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transform {
    pub translate: Point,
    pub scale: f64,
}

impl Default for Transform {
    fn default() -> Transform {
        Transform {
            translate: Point::default(),
            scale: 1.0,
        }
    }
}

/// What a file holds that the reader does not read, named.
#[derive(Clone, Debug, PartialEq)]
pub struct SvgError(pub String);

fn error<T>(what: impl Into<String>) -> Result<T, SvgError> {
    Err(SvgError(what.into()))
}

#[derive(Clone, Debug, PartialEq)]
pub struct MascotArt {
    /// x, y, width, height.
    pub view_box: [f64; 4],
    pub paths: Vec<Path>,
    pub circles: Vec<Circle>,
    pub stops: Vec<Stop>,
    /// The transform of the one `<g transform=…>`, identity when there is none.
    pub group_transform: Transform,
}

impl MascotArt {
    pub fn path(&self, id: &str) -> Option<&Path> {
        self.paths.iter().find(|p| p.id.as_deref() == Some(id))
    }

    pub fn path_with_class(&self, class: &str) -> Option<&Path> {
        self.paths
            .iter()
            .find(|p| p.class.as_deref() == Some(class))
    }

    pub fn parse(svg: &str) -> Result<MascotArt, SvgError> {
        let mut art = MascotArt {
            view_box: [0.0; 4],
            paths: Vec::new(),
            circles: Vec::new(),
            stops: Vec::new(),
            group_transform: Transform::default(),
        };
        let mut saw_transform = false;
        for chunk in svg.split('<') {
            let tag_len = chunk
                .find(|c: char| c.is_whitespace() || c == '>' || c == '/')
                .unwrap_or(chunk.len());
            let tag = &chunk[..tag_len];
            let a = attributes(&chunk[tag_len..])?;
            if tag != "g" && a.contains_key("transform") {
                return error(format!("transform on {tag}"));
            }
            let get = |name: &str| a.get(name).map(String::as_str);
            match tag {
                "svg" => {
                    let parts = numbers(get("viewBox").unwrap_or(""))?;
                    let &[x, y, width, height] = parts.as_slice() else {
                        return error("viewBox");
                    };
                    art.view_box = [x, y, width, height];
                }
                "path" => {
                    if get("display") == Some("none") && get("id") != Some("bottom-wave") {
                        continue;
                    }
                    art.paths.push(Path {
                        id: get("id").map(str::to_owned),
                        class: get("class").map(str::to_owned),
                        commands: commands(get("d").unwrap_or(""))?,
                        fill: get("fill").map(str::to_owned),
                        stroke: get("stroke").map(str::to_owned),
                        stroke_width: get("stroke-width").map(number).transpose()?,
                    });
                }
                "circle" => art.circles.push(Circle {
                    center: Point {
                        x: number(get("cx").unwrap_or(""))?,
                        y: number(get("cy").unwrap_or(""))?,
                    },
                    radius: number(get("r").unwrap_or(""))?,
                    fill: get("fill").map(str::to_owned),
                    opacity: get("opacity").map(number).transpose()?.unwrap_or(1.0),
                }),
                "stop" => art.stops.push(Stop {
                    offset: get("offset").map(number).transpose()?.unwrap_or(0.0),
                    color: get("stop-color").unwrap_or("").to_owned(),
                }),
                "g" => {
                    if let Some(text) = get("transform") {
                        if saw_transform {
                            return error("second transform");
                        }
                        art.group_transform = transform(text)?;
                        saw_transform = true;
                    }
                }
                _ => {}
            }
        }
        if art.paths.is_empty() || art.view_box[2] <= 0.0 {
            return error("empty");
        }
        Ok(art)
    }
}

/// The `name="value"` pairs of one tag, up to its end; single quotes are not used by the brand files.
fn attributes(text: &str) -> Result<HashMap<String, String>, SvgError> {
    let mut result = HashMap::new();
    let mut rest = text;
    while let Some(equals) = rest.find('=') {
        let name = rest[..equals]
            .split_whitespace()
            .last()
            .unwrap_or("")
            .to_owned();
        rest = &rest[equals + 1..];
        let Some(quoted) = rest.strip_prefix('"') else {
            return error(format!("attribute {name}"));
        };
        let Some(close) = quoted.find('"') else {
            return error(format!("attribute {name}"));
        };
        result.insert(name, quoted[..close].to_owned());
        rest = &quoted[close + 1..];
        if rest.starts_with('>') || rest.starts_with("/>") {
            break;
        }
    }
    Ok(result)
}

/// One number; one that is not finite is an error too, as nothing could draw it.
fn number(text: &str) -> Result<f64, SvgError> {
    match text.trim().parse::<f64>() {
        Ok(value) if value.is_finite() => Ok(value),
        _ => error(format!("number {text}")),
    }
}

fn numbers(text: &str) -> Result<Vec<f64>, SvgError> {
    text.split(|c: char| c.is_whitespace() || c == ',')
        .filter(|part| !part.is_empty())
        .map(number)
        .collect()
}

/// `translate(x y)`, `scale(s)` or `translate(x y) scale(s)`, the only forms the brand files use; they apply in that
/// order, so any other list is an error.
fn transform(text: &str) -> Result<Transform, SvgError> {
    let mut result = Transform::default();
    let mut names = Vec::new();
    let mut rest = text;
    while let Some(open) = rest.find('(') {
        let Some(close) = rest[open..].find(')').map(|at| open + at) else {
            return error("transform");
        };
        let name = rest[..open].trim_matches([' ', '\t']);
        let values = numbers(&rest[open + 1..close])?;
        match (name, values.as_slice()) {
            ("translate", &[x, y]) => result.translate = Point { x, y },
            ("scale", &[scale]) => result.scale = scale,
            _ => return error(format!("transform {name}")),
        }
        names.push(name);
        rest = &rest[close + 1..];
    }
    if !rest.chars().all(char::is_whitespace)
        || !["translate", "scale", "translate scale"].contains(&names.join(" ").as_str())
    {
        return error("transform");
    }
    Ok(result)
}

/// Absolute commands only (the brand files use no relative ones); H, V and S are expanded here.
fn commands(d: &str) -> Result<Vec<PathCommand>, SvgError> {
    let mut out = Vec::new();
    let mut current = Point::default();
    let mut last_control: Option<Point> = None;
    let mut buffer = String::new();
    let mut command: Option<char> = None;
    let mut flush = |command: Option<char>, buffer: &mut String| -> Result<(), SvgError> {
        let Some(c) = command else {
            return Ok(());
        };
        let v = numbers(buffer)?;
        let point = |i: usize| Point {
            x: v[i],
            y: v[i + 1],
        };
        let count = |n: usize| {
            if v.len() == n {
                Ok(())
            } else {
                error(c.to_string())
            }
        };
        match c {
            'M' | 'L' => {
                count(2)?;
                current = point(0);
                out.push(if c == 'M' {
                    PathCommand::Move(current)
                } else {
                    PathCommand::Line(current)
                });
                last_control = None;
            }
            'H' | 'V' => {
                count(1)?;
                if c == 'H' {
                    current.x = v[0];
                } else {
                    current.y = v[0];
                }
                out.push(PathCommand::Line(current));
                last_control = None;
            }
            'Q' => {
                count(4)?;
                out.push(PathCommand::Quad {
                    control: point(0),
                    to: point(2),
                });
                current = point(2);
                last_control = None;
            }
            'C' => {
                count(6)?;
                out.push(PathCommand::Cubic {
                    control1: point(0),
                    control2: point(2),
                    to: point(4),
                });
                last_control = Some(point(2));
                current = point(4);
            }
            'S' => {
                count(4)?;
                let reflected = last_control.map_or(current, |control| Point {
                    x: 2.0 * current.x - control.x,
                    y: 2.0 * current.y - control.y,
                });
                out.push(PathCommand::Cubic {
                    control1: reflected,
                    control2: point(0),
                    to: point(2),
                });
                last_control = Some(point(0));
                current = point(2);
            }
            _ => {
                count(0)?;
                out.push(PathCommand::Close);
                last_control = None;
            }
        }
        buffer.clear();
        Ok(())
    };
    for ch in d.chars() {
        if "MLHVCSQZ".contains(ch) {
            flush(command, &mut buffer)?;
            command = Some(ch);
        } else {
            buffer.push(ch);
        }
    }
    flush(command, &mut buffer)?;
    if !matches!(out.first(), Some(PathCommand::Move(_))) {
        return error("start");
    }
    Ok(out)
}

/// A closed body whose straight bottom segment is the wave at `level` 0 to 1 (identity.md, Listening): the wave's
/// points move away from the baseline by `level` times their drawn offset. The silhouette stays one closed shape.
pub fn body_with_wave(body: &[PathCommand], wave: &[PathCommand], level: f64) -> Vec<PathCommand> {
    // The bottom segment is the longest horizontal line; the wave path runs the other way, so it is reversed.
    let mut bottom: Option<(usize, Point, Point)> = None;
    let mut current = Point::default();
    for (i, command) in body.iter().enumerate() {
        match *command {
            PathCommand::Move(p) => current = p,
            PathCommand::Line(p) => {
                let longest = bottom.map_or(0.0, |(_, from, to)| (to.x - from.x).abs());
                if p.y == current.y && (p.x - current.x).abs() > longest {
                    bottom = Some((i, current, p));
                }
                current = p;
            }
            PathCommand::Quad { to, .. } | PathCommand::Cubic { to, .. } => current = to,
            PathCommand::Close => {}
        }
    }
    let Some((index, from, to)) = bottom.filter(|_| level > 0.0) else {
        return body.to_vec();
    };
    let mut segments = Vec::new();
    let mut points = Vec::new();
    for command in wave {
        match *command {
            PathCommand::Move(p) => points = vec![p],
            PathCommand::Cubic {
                control1,
                control2,
                to,
            } => {
                segments.push((control1, control2));
                points.push(to);
            }
            _ => {}
        }
    }
    // A wave that does not span exactly that segment would tear the outline, so the body stays as it is.
    if segments.is_empty()
        || segments.len() + 1 != points.len()
        || points.first() != Some(&to)
        || points.last() != Some(&from)
    {
        return body.to_vec();
    }
    let lift = |p: Point| Point {
        x: p.x,
        y: from.y + (p.y - from.y) * level,
    };
    let replacement = (0..segments.len()).rev().map(|i| PathCommand::Cubic {
        control1: lift(segments[i].1),
        control2: lift(segments[i].0),
        to: lift(points[i]),
    });
    let mut out = body.to_vec();
    out.splice(index..=index, replacement);
    out
}

/// The three brand files the mascot is drawn from.
#[derive(Clone, Debug, PartialEq)]
pub struct ArtSet {
    pub base: MascotArt,
    pub recording: MascotArt,
    pub ready: MascotArt,
}

/// What she shows (docs/brand/motion.md).
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Pose {
    Idle,
    /// Recording, with the wave at the sampled level, 0 to 1.
    Listening(f64),
    Paused,
    /// Notes ready: `turn` of one whole turn done, 0 to 1, and whether the check shows.
    Ready {
        turn: f64,
        check: bool,
    },
}

/// A 2-D affine map: `x' = a x + c y + tx`, `y' = b x + d y + ty`, as Core Graphics and Direct2D write it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Affine {
    pub a: f64,
    pub b: f64,
    pub c: f64,
    pub d: f64,
    pub tx: f64,
    pub ty: f64,
}

impl Affine {
    pub fn apply(&self, p: Point) -> Point {
        Point {
            x: self.a * p.x + self.c * p.y + self.tx,
            y: self.b * p.x + self.d * p.y + self.ty,
        }
    }

    /// This map after a translation, as Core Graphics' `translatedBy`.
    fn translated(self, x: f64, y: f64) -> Affine {
        Affine {
            tx: self.a * x + self.c * y + self.tx,
            ty: self.b * x + self.d * y + self.ty,
            ..self
        }
    }

    fn scaled(self, s: f64) -> Affine {
        Affine {
            a: self.a * s,
            b: self.b * s,
            c: self.c * s,
            d: self.d * s,
            ..self
        }
    }

    fn rotated(self, angle: f64) -> Affine {
        let (sin, cos) = angle.sin_cos();
        Affine {
            a: self.a * cos + self.c * sin,
            b: self.b * cos + self.d * sin,
            c: self.c * cos - self.a * sin,
            d: self.d * cos - self.b * sin,
            ..self
        }
    }

    /// Brand units to output units, under any turn.
    fn unit(&self) -> f64 {
        self.a.hypot(self.b)
    }

    fn commands(&self, commands: &[PathCommand]) -> Vec<PathCommand> {
        commands
            .iter()
            .map(|command| match *command {
                PathCommand::Move(p) => PathCommand::Move(self.apply(p)),
                PathCommand::Line(p) => PathCommand::Line(self.apply(p)),
                PathCommand::Quad { control, to } => PathCommand::Quad {
                    control: self.apply(control),
                    to: self.apply(to),
                },
                PathCommand::Cubic {
                    control1,
                    control2,
                    to,
                } => PathCommand::Cubic {
                    control1: self.apply(control1),
                    control2: self.apply(control2),
                    to: self.apply(to),
                },
                PathCommand::Close => PathCommand::Close,
            })
            .collect()
    }
}

/// An eye: a dot, or a short line while she blinks.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Eye {
    Open { center: Point, radius: f64 },
    Closed { from: Point, to: Point, width: f64 },
}

/// A circle of the recording light, in the colour `Frame::light` names, at its own opacity.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Light {
    pub center: Point,
    pub radius: f64,
    pub opacity: f64,
}

/// One still frame of her in output units, as the Mac's `MascotDrawing` draws it. Colours are named, not resolved:
/// the body takes `stops` from `gradient.0` to `gradient.1`, the eyes the brand `eyes` token, the light the dark
/// mode's `light` token and the check its `success` token, round-capped and round-joined.
#[derive(Clone, Debug, PartialEq)]
pub struct Frame {
    pub body: Vec<PathCommand>,
    pub gradient: (Point, Point),
    pub stops: Vec<Stop>,
    pub eyes: Vec<Eye>,
    pub lights: Vec<Light>,
    /// `recording`, or `muted` while paused.
    pub light: &'static str,
    /// The check's path and its stroke width.
    pub check: Option<(Vec<PathCommand>, f64)>,
}

/// Her frame fitted and centred in `width` by `height` output units.
pub fn frame(art: &ArtSet, pose: Pose, blinking: bool, width: f64, height: f64) -> Frame {
    let [min_x, min_y, box_width, box_height] = art.base.view_box;
    let scale = (width / box_width).min(height / box_height);
    // The brand space fitted and centred; the recording light and the check stay where their files place them.
    let plain = Affine {
        a: 1.0,
        b: 0.0,
        c: 0.0,
        d: 1.0,
        tx: (width - box_width * scale) / 2.0,
        ty: (height - box_height * scale) / 2.0,
    }
    .scaled(scale)
    .translated(-min_x, -min_y);
    let mut t = plain;
    let mut body = art
        .base
        .path("body")
        .map(|p| p.commands.clone())
        .unwrap_or_default();
    let mut lights = Vec::new();
    let mut check = None;
    let mut turn = 0.0;
    match pose {
        Pose::Listening(_) | Pose::Paused => {
            if let Pose::Listening(level) = pose {
                let wave = art
                    .base
                    .path("bottom-wave")
                    .map(|p| p.commands.as_slice())
                    .unwrap_or_default();
                body = body_with_wave(&body, wave, level.clamp(0.0, 1.0));
            }
            let g = art.recording.group_transform;
            t = t.translated(g.translate.x, g.translate.y).scaled(g.scale);
            // The eyes take their fill from their group, so the circles with a fill of their own are the light.
            lights = art
                .recording
                .circles
                .iter()
                .filter(|circle| circle.fill.is_some())
                .map(|circle| Light {
                    center: plain.apply(circle.center),
                    radius: circle.radius * scale,
                    opacity: circle.opacity,
                })
                .collect();
        }
        Pose::Ready {
            turn: done,
            check: shows,
        } => {
            turn = done.clamp(0.0, 1.0);
            if shows {
                check = art.ready.path_with_class("check").map(|p| {
                    (
                        plain.commands(&p.commands),
                        p.stroke_width.unwrap_or(1.0) * scale,
                    )
                });
            }
        }
        Pose::Idle => {}
    }
    let (low, high) = bounds(&body);
    // The turn is about the body's own centre, once (docs/brand/motion.md).
    if turn > 0.0 && turn < 1.0 {
        let (mid_x, mid_y) = ((low.x + high.x) / 2.0, (low.y + high.y) / 2.0);
        t = t
            .translated(mid_x, mid_y)
            .rotated(turn * std::f64::consts::TAU)
            .translated(-mid_x, -mid_y);
    }
    let unit = t.unit();
    let eyes = art
        .base
        .circles
        .iter()
        .map(|eye| {
            let (center, radius) = (t.apply(eye.center), eye.radius * unit);
            if blinking {
                Eye::Closed {
                    from: Point {
                        x: center.x - radius,
                        y: center.y,
                    },
                    to: Point {
                        x: center.x + radius,
                        y: center.y,
                    },
                    width: (radius / 2.0).max(1.0),
                }
            } else {
                Eye::Open { center, radius }
            }
        })
        .collect();
    Frame {
        body: t.commands(&body),
        // Corner to corner of the body's box, as the SVG's objectBoundingBox, turning with her.
        gradient: (t.apply(low), t.apply(high)),
        stops: art.base.stops.clone(),
        eyes,
        lights,
        light: if pose == Pose::Paused {
            "muted"
        } else {
            "recording"
        },
        check,
    }
}

/// The tight box of a path: its points and the extremes of its curves, as Core Graphics' `boundingBoxOfPath` gives.
fn bounds(commands: &[PathCommand]) -> (Point, Point) {
    let mut low = Point {
        x: f64::INFINITY,
        y: f64::INFINITY,
    };
    let mut high = Point {
        x: f64::NEG_INFINITY,
        y: f64::NEG_INFINITY,
    };
    let mut add = |p: Point| {
        low = Point {
            x: low.x.min(p.x),
            y: low.y.min(p.y),
        };
        high = Point {
            x: high.x.max(p.x),
            y: high.y.max(p.y),
        };
    };
    let mut current = Point::default();
    for command in commands {
        match *command {
            PathCommand::Move(p) | PathCommand::Line(p) => {
                add(p);
                current = p;
            }
            PathCommand::Quad { control, to } => {
                let at = |t: f64| {
                    let u = 1.0 - t;
                    Point {
                        x: u * u * current.x + 2.0 * u * t * control.x + t * t * to.x,
                        y: u * u * current.y + 2.0 * u * t * control.y + t * t * to.y,
                    }
                };
                for t in quad_extremes(current, control, to) {
                    add(at(t));
                }
                add(to);
                current = to;
            }
            PathCommand::Cubic {
                control1,
                control2,
                to,
            } => {
                let at = |t: f64| {
                    let u = 1.0 - t;
                    let (w0, w1, w2, w3) = (u * u * u, 3.0 * u * u * t, 3.0 * u * t * t, t * t * t);
                    Point {
                        x: w0 * current.x + w1 * control1.x + w2 * control2.x + w3 * to.x,
                        y: w0 * current.y + w1 * control1.y + w2 * control2.y + w3 * to.y,
                    }
                };
                for t in cubic_extremes(current, control1, control2, to) {
                    add(at(t));
                }
                add(to);
                current = to;
            }
            PathCommand::Close => {}
        }
    }
    (low, high)
}

/// Where a quadratic's x or y turns, inside the curve.
fn quad_extremes(p0: Point, p1: Point, p2: Point) -> Vec<f64> {
    [(p0.x, p1.x, p2.x), (p0.y, p1.y, p2.y)]
        .into_iter()
        .filter_map(|(a, b, c)| {
            let denominator = a - 2.0 * b + c;
            (denominator != 0.0).then(|| (a - b) / denominator)
        })
        .filter(|t| *t > 0.0 && *t < 1.0)
        .collect()
}

/// Where a cubic's x or y turns, inside the curve: the roots of its derivative.
fn cubic_extremes(p0: Point, p1: Point, p2: Point, p3: Point) -> Vec<f64> {
    let mut roots = Vec::new();
    for (a, b, c, d) in [(p0.x, p1.x, p2.x, p3.x), (p0.y, p1.y, p2.y, p3.y)] {
        // The derivative over 3: qa t^2 + qb t + qc.
        let (qa, qb, qc) = (-a + 3.0 * b - 3.0 * c + d, 2.0 * (a - 2.0 * b + c), b - a);
        if qa.abs() < 1e-12 {
            if qb != 0.0 {
                roots.push(-qc / qb);
            }
        } else {
            let discriminant = qb * qb - 4.0 * qa * qc;
            if discriminant >= 0.0 {
                let root = discriminant.sqrt();
                roots.push((-qb + root) / (2.0 * qa));
                roots.push((-qb - root) / (2.0 * qa));
            }
        }
    }
    roots.retain(|t| *t > 0.0 && *t < 1.0);
    roots
}

#[cfg(test)]
mod tests {
    use super::{ArtSet, Eye, MascotArt, PathCommand, Point, Pose, body_with_wave, frame};
    use serde::Deserialize;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Fixture {
        files: Vec<File>,
        errors: Vec<Named>,
        transforms: Vec<TransformCase>,
        #[serde(rename = "badTransforms")]
        bad_transforms: Vec<String>,
        waves: Vec<Wave>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct File {
        file: String,
        path_count: usize,
        view_box: Option<[f64; 4]>,
        #[serde(default)]
        paths: Vec<Counted>,
        #[serde(default)]
        classes: Vec<ClassCounted>,
        circles: Option<Vec<CircleCase>>,
        stops: Option<Vec<StopCase>>,
        transform: Option<TransformCase>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Counted {
        id: String,
        commands: usize,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ClassCounted {
        class: String,
        commands: usize,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CircleCase {
        center: [f64; 2],
        radius: f64,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct StopCase {
        offset: f64,
        color: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TransformCase {
        #[serde(default)]
        transform: String,
        translate: [f64; 2],
        scale: f64,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Named {
        name: String,
        svg: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Wave {
        name: String,
        level: f64,
        commands: usize,
        #[serde(default)]
        ends: Vec<[f64; 2]>,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/mascot/art.json"
        ))
        .unwrap()
    }

    fn brand(name: &str) -> MascotArt {
        let path = format!(
            "{}/../../../../shared/brand/mascot/{name}",
            env!("CARGO_MANIFEST_DIR")
        );
        MascotArt::parse(&std::fs::read_to_string(&path).unwrap())
            .unwrap_or_else(|e| panic!("{name}: {e:?}"))
    }

    fn assert_close(actual: Point, expected: [f64; 2], what: &str) {
        assert!(
            (actual.x - expected[0]).abs() < 1e-9 && (actual.y - expected[1]).abs() < 1e-9,
            "{what}: {actual:?} is not {expected:?}"
        );
    }

    #[test]
    fn the_brand_files_read_as_the_mac_reads_them() {
        for case in fixture().files {
            let art = brand(&case.file);
            let name = &case.file;
            assert_eq!(art.paths.len(), case.path_count, "{name}: paths");
            if let Some(view_box) = case.view_box {
                assert_eq!(art.view_box, view_box, "{name}: viewBox");
            }
            for path in case.paths {
                let found = art
                    .path(&path.id)
                    .unwrap_or_else(|| panic!("{name}: #{}", path.id));
                assert_eq!(found.commands.len(), path.commands, "{name}: #{}", path.id);
            }
            for path in case.classes {
                let found = art
                    .path_with_class(&path.class)
                    .unwrap_or_else(|| panic!("{name}: .{}", path.class));
                assert_eq!(
                    found.commands.len(),
                    path.commands,
                    "{name}: .{}",
                    path.class
                );
            }
            if let Some(circles) = case.circles {
                assert_eq!(art.circles.len(), circles.len(), "{name}: circles");
                for (circle, expected) in art.circles.iter().zip(circles) {
                    assert_close(circle.center, expected.center, name);
                    assert_eq!(circle.radius, expected.radius, "{name}: radius");
                }
            }
            if let Some(stops) = case.stops {
                let read: Vec<_> = art
                    .stops
                    .iter()
                    .map(|s| (s.offset, s.color.as_str()))
                    .collect();
                let expected: Vec<_> = stops.iter().map(|s| (s.offset, s.color.as_str())).collect();
                assert_eq!(read, expected, "{name}: stops");
            }
            if let Some(transform) = case.transform {
                assert_close(art.group_transform.translate, transform.translate, name);
                assert_eq!(art.group_transform.scale, transform.scale, "{name}: scale");
            }
        }
    }

    #[test]
    fn anything_the_reader_does_not_read_is_an_error() {
        let fixture = fixture();
        for case in fixture.errors {
            assert!(MascotArt::parse(&case.svg).is_err(), "{}", case.name);
        }
        let svg = |transform: &str| {
            format!(
                "<svg viewBox=\"0 0 1 1\"><g transform=\"{transform}\"><path d=\"M0 0Z\"/></g></svg>"
            )
        };
        for case in fixture.transforms {
            let art = MascotArt::parse(&svg(&case.transform)).unwrap();
            assert_close(
                art.group_transform.translate,
                case.translate,
                &case.transform,
            );
            assert_eq!(art.group_transform.scale, case.scale, "{}", case.transform);
        }
        for bad in fixture.bad_transforms {
            assert!(MascotArt::parse(&svg(&bad)).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn the_wave_replaces_the_bottom_segment_scaled_by_the_level() {
        let base = brand("delia-base.svg");
        let body = &base.path("body").unwrap().commands;
        let wave = &base.path("bottom-wave").unwrap().commands;
        for case in fixture().waves {
            let shaped = body_with_wave(body, wave, case.level);
            assert_eq!(shaped.len(), case.commands, "{}", case.name);
            assert_eq!(shaped.last(), Some(&PathCommand::Close), "{}", case.name);
            if case.ends.is_empty() {
                assert_eq!(&shaped, body, "{}", case.name);
            }
            for (at, end) in case.ends.iter().enumerate() {
                let PathCommand::Cubic { to, .. } = shaped[4 + at] else {
                    panic!("{}: command {} is not a curve", case.name, 4 + at);
                };
                assert_close(to, *end, &case.name);
            }
        }
    }

    fn art() -> ArtSet {
        ArtSet {
            base: brand("delia-base.svg"),
            recording: brand("delia-recording.svg"),
            ready: brand("delia-ready.svg"),
        }
    }

    fn open_eyes(eyes: &[Eye]) -> Vec<(Point, f64)> {
        eyes.iter()
            .map(|eye| match *eye {
                Eye::Open { center, radius } => (center, radius),
                Eye::Closed { .. } => panic!("a closed eye"),
            })
            .collect()
    }

    #[test]
    fn she_is_fitted_and_centred_with_the_gradient_over_her_body_box() {
        // 128 brand units in 32: a quarter, 16 units in from each side of 64.
        let idle = frame(&art(), Pose::Idle, false, 64.0, 32.0);
        assert_eq!(
            idle.body[0],
            PathCommand::Move(Point {
                x: 16.0 + 55.34 / 4.0,
                y: 21.0 / 4.0
            })
        );
        let eyes = open_eyes(&idle.eyes);
        assert_close(eyes[0].0, [16.0 + 12.0, 18.0], "left eye");
        assert_close(eyes[1].0, [16.0 + 20.0, 18.0], "right eye");
        assert!((eyes[0].1 - 4.5 / 4.0).abs() < 1e-9);
        // The body's tight box: the top corner's curve peaks at 13.5, not at its control point 6; the sides are
        // symmetric about her centre.
        let (low, high) = idle.gradient;
        assert!(
            (low.y - 13.5 / 4.0).abs() < 1e-9 && (high.y - 110.0 / 4.0).abs() < 1e-9,
            "{low:?} {high:?}"
        );
        assert!(
            ((low.x + high.x) / 2.0 - 32.0).abs() < 1e-9 && low.x > 16.0 + 9.0 / 4.0,
            "{low:?} {high:?}"
        );
        assert!(idle.lights.is_empty() && idle.check.is_none());
    }

    #[test]
    fn recording_moves_her_by_its_group_and_keeps_the_light_where_its_file_puts_it() {
        let listening = frame(&art(), Pose::Listening(0.5), false, 128.0, 128.0);
        assert_eq!(listening.body.len(), 9, "the wave at half the level");
        assert_close(
            match listening.body[0] {
                PathCommand::Move(p) => p,
                _ => panic!("no move"),
            },
            [4.0 + 55.34 * 0.9375, 10.0 + 21.0 * 0.9375],
            "the body under the group transform",
        );
        let lights: Vec<_> = listening
            .lights
            .iter()
            .map(|l| (l.center, l.radius, l.opacity))
            .collect();
        assert_eq!(lights.len(), 2, "the eyes are not the light");
        assert_close(lights[0].0, [64.0, 9.0], "the halo");
        assert_eq!((lights[0].1, lights[0].2), (7.0, 0.13));
        assert_eq!((lights[1].1, lights[1].2), (3.2, 1.0));
        assert_eq!(listening.light, "recording");
        let paused = frame(&art(), Pose::Paused, false, 128.0, 128.0);
        assert_eq!(
            (paused.body.len(), paused.light, paused.lights.len()),
            (7, "muted", 2)
        );
        assert_eq!(
            frame(&art(), Pose::Listening(3.0), false, 128.0, 128.0).body,
            frame(&art(), Pose::Listening(1.0), false, 128.0, 128.0).body
        );
    }

    #[test]
    fn a_blink_closes_the_eyes_to_short_lines() {
        let small = frame(&art(), Pose::Idle, true, 64.0, 32.0);
        let Eye::Closed { from, to, width } = small.eyes[0] else {
            panic!("an open eye");
        };
        assert_close(from, [28.0 - 1.125, 18.0], "from");
        assert_close(to, [28.0 + 1.125, 18.0], "to");
        assert_eq!(width, 1.0, "never thinner than one unit");
        let Eye::Closed { width, .. } = frame(&art(), Pose::Idle, true, 512.0, 512.0).eyes[0]
        else {
            panic!("an open eye");
        };
        assert_eq!(width, 4.5 * 4.0 / 2.0);
    }

    #[test]
    fn notes_ready_turns_her_about_her_body_and_lands_the_check() {
        // Half a turn about the body box's centre (64, 61.75) sends the left eye to (80, 51.5).
        let half = frame(
            &art(),
            Pose::Ready {
                turn: 0.5,
                check: false,
            },
            false,
            128.0,
            128.0,
        );
        assert_close(
            open_eyes(&half.eyes)[0].0,
            [80.0, 51.5],
            "left eye half way",
        );
        assert!(half.check.is_none());
        let done = frame(
            &art(),
            Pose::Ready {
                turn: 1.0,
                check: true,
            },
            false,
            128.0,
            128.0,
        );
        assert_close(
            open_eyes(&done.eyes)[0].0,
            [48.0, 72.0],
            "a whole turn is no turn",
        );
        let (check, width) = done.check.expect("the check");
        assert_eq!((check.len(), width), (3, 4.0));
        assert_eq!(done.light, "recording");
    }
}
