use crate::{Line, Word};

struct Segment<'a> {
    time: Option<f64>,
    text: &'a str,
}

struct Entry<'a> {
    time: f64,
    word_shift: f64,
    text: String,
    segments: Vec<Segment<'a>>,
    translation: Option<String>,
}

pub fn parse(text: &str) -> Vec<Line> {
    let mut offset = 0.0;
    let mut entries = Vec::new();
    let source = text.strip_prefix('\u{feff}').unwrap_or(text);
    for raw_line in source.split(is_newline) {
        let mut rest = raw_line.trim();
        let mut stamps = Vec::new();
        while let Some((tag, tail)) = rest.strip_prefix('[').and_then(|text| text.split_once(']')) {
            if let Some(time) = timestamp(tag) {
                stamps.push(time);
            } else if let Some(value) = offset_value(tag) {
                if let Ok(milliseconds) = value.trim().replace('+', "").parse::<f64>() {
                    if milliseconds.is_finite() {
                        offset = milliseconds / 1000.0;
                    }
                }
            } else if !stamps.is_empty() {
                break;
            }
            rest = tail;
        }
        let Some(&first_stamp) = stamps.first() else {
            continue;
        };
        let segments = inline_segments(rest);
        let line_text = if segments.is_empty() {
            rest.trim().to_owned()
        } else {
            let text: String = segments.iter().map(|segment| segment.text).collect();
            text.trim().to_owned()
        };
        for time in stamps {
            entries.push(Entry {
                time,
                word_shift: time - first_stamp,
                text: line_text.clone(),
                segments: segments
                    .iter()
                    .map(|segment| Segment {
                        time: segment.time,
                        text: segment.text,
                    })
                    .collect(),
                translation: None,
            });
        }
    }

    entries.sort_by(|left, right| left.time.total_cmp(&right.time));
    let mut merged: Vec<Entry<'_>> = Vec::with_capacity(entries.len());
    for mut entry in entries {
        entry.time -= offset;
        if let Some(previous) = merged.last_mut().filter(|line| line.time == entry.time) {
            if entry.text.is_empty() {
                continue;
            }
            if previous.translation.is_none() && !previous.text.is_empty() {
                previous.translation = Some(entry.text);
                continue;
            }
        }
        merged.push(entry);
    }

    let mut entries = merged.into_iter().peekable();
    let mut lines = Vec::with_capacity(entries.len());
    while let Some(entry) = entries.next() {
        let next_line_time = entries.peek().map(|line| line.time);
        let mut words = Vec::new();
        let shift = |time| time + entry.word_shift - offset;
        let mut segments = entry.segments.into_iter().enumerate().peekable();
        while let Some((index, segment)) = segments.next() {
            if segment.text.is_empty() {
                continue;
            }
            let Some(start) = segment
                .time
                .map(shift)
                .or((index == 0).then_some(entry.time))
            else {
                continue;
            };
            let end = segments
                .peek()
                .and_then(|(_, next)| next.time)
                .map(shift)
                .or(next_line_time)
                .unwrap_or(start + 1.0)
                .max(start);
            words.push(Word {
                text: segment.text.to_owned(),
                start,
                end,
            });
        }
        lines.push(Line {
            time: entry.time,
            text: entry.text,
            words,
            translation: entry.translation,
            transliteration: None,
        });
    }
    lines
}

pub fn is_newline(character: char) -> bool {
    matches!(
        character,
        '\n' | '\r' | '\u{b}' | '\u{c}' | '\u{85}' | '\u{2028}' | '\u{2029}'
    )
}

fn inline_segments(text: &str) -> Vec<Segment<'_>> {
    let mut segments = Vec::new();
    let mut time = None;
    let mut start = 0;
    let mut closings = text.match_indices('>').peekable();
    for (open, _) in text.match_indices('<') {
        while closings.peek().is_some_and(|&(close, _)| close < open) {
            closings.next();
        }
        let Some(&(close, _)) = closings.peek() else {
            break;
        };
        if let Some(stamp) = timestamp(&text[open + 1..close]) {
            if time.is_some() || open > start {
                segments.push(Segment {
                    time,
                    text: &text[start..open],
                });
            }
            time = Some(stamp);
            start = close + 1;
        }
    }
    if let Some(time) = time {
        segments.push(Segment {
            time: Some(time),
            text: &text[start..],
        });
    }
    segments
}

fn offset_value(tag: &str) -> Option<&str> {
    let (name, value) = tag.split_once(':')?;
    name.trim().eq_ignore_ascii_case("offset").then_some(value)
}

fn timestamp(tag: &str) -> Option<f64> {
    let (minutes, rest) = tag.split_once(':')?;
    let minutes = digits(minutes)?;
    let (seconds, fraction) = match rest.split_once(':').or_else(|| rest.split_once('.')) {
        Some((seconds, fraction)) => (
            digits(seconds)?,
            digits(fraction)? / 10_f64.powi(fraction.len() as i32),
        ),
        None => (digits(rest)?, 0.0),
    };
    Some(minutes * 60.0 + (seconds + fraction))
}

fn digits(value: &str) -> Option<f64> {
    if value.is_empty() || value.len() > 6 || !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    value.parse().ok()
}
