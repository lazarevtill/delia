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
    Quad { control: Point, to: Point },
    Cubic { control1: Point, control2: Point, to: Point },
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
        self.paths.iter().find(|p| p.class.as_deref() == Some(class))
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
        let name = rest[..equals].split_whitespace().last().unwrap_or("").to_owned();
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
        let point = |i: usize| Point { x: v[i], y: v[i + 1] };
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

#[cfg(test)]
mod tests {
    use super::{MascotArt, PathCommand, Point, body_with_wave};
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
                let found = art.path(&path.id).unwrap_or_else(|| panic!("{name}: #{}", path.id));
                assert_eq!(found.commands.len(), path.commands, "{name}: #{}", path.id);
            }
            for path in case.classes {
                let found = art
                    .path_with_class(&path.class)
                    .unwrap_or_else(|| panic!("{name}: .{}", path.class));
                assert_eq!(found.commands.len(), path.commands, "{name}: .{}", path.class);
            }
            if let Some(circles) = case.circles {
                assert_eq!(art.circles.len(), circles.len(), "{name}: circles");
                for (circle, expected) in art.circles.iter().zip(circles) {
                    assert_close(circle.center, expected.center, name);
                    assert_eq!(circle.radius, expected.radius, "{name}: radius");
                }
            }
            if let Some(stops) = case.stops {
                let read: Vec<_> = art.stops.iter().map(|s| (s.offset, s.color.as_str())).collect();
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
            format!("<svg viewBox=\"0 0 1 1\"><g transform=\"{transform}\"><path d=\"M0 0Z\"/></g></svg>")
        };
        for case in fixture.transforms {
            let art = MascotArt::parse(&svg(&case.transform)).unwrap();
            assert_close(art.group_transform.translate, case.translate, &case.transform);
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
}
