use crate::{borrow_slice, Bytes, LineView};
use std::fmt::Write;

#[repr(C)]
pub struct TrackView {
    title: Bytes,
    artist: Bytes,
    album: Bytes,
    duration: f64,
}

pub struct Options {
    pub translation: bool,
    pub transliteration: bool,
}

pub fn timestamp(time: f64, srt: bool) -> String {
    if srt {
        let millis = (time.max(0.0) * 1000.0).round() as u64;
        format!(
            "{:02}:{:02}:{:02},{:03}",
            millis / 3_600_000,
            (millis / 60_000) % 60,
            (millis / 1000) % 60,
            millis % 1000
        )
    } else {
        let centis = (time.max(0.0) * 100.0).round() as u64;
        format!(
            "{:02}:{:02}.{:02}",
            centis / 6000,
            (centis / 100) % 60,
            centis % 100
        )
    }
}

pub unsafe fn format(
    lines: &[LineView],
    plain_text: Bytes,
    track: &TrackView,
    format: u32,
    options: Options,
) -> String {
    let mut output = String::new();
    let title = track.title.text().unwrap_or_default();
    let artist = track.artist.text().unwrap_or_default();
    let album = track.album.text().unwrap_or_default();
    match format {
        0 | 1 => {
            for (tag, value) in [("ti", title), ("ar", artist), ("al", album)] {
                if !value.is_empty() {
                    let value = value.replace(']', ")");
                    let _ = writeln!(output, "[{tag}:{}]", single_line(&value));
                }
            }
            if track.duration > 0.0 {
                let seconds = track.duration.round() as u64;
                let _ = writeln!(output, "[length:{:02}:{:02}]", seconds / 60, seconds % 60);
            }
            output.push_str("[re:Apple Music Lyrics]\n\n");
            for line in lines {
                let stamp = timestamp(line.time, false);
                let _ = write!(output, "[{stamp}]");
                let words = borrow_slice(line.words, line.word_count);
                if let Some(last) = words.last().filter(|_| format == 1) {
                    for word in words {
                        let _ = write!(
                            output,
                            "<{}>{}",
                            timestamp(word.start, false),
                            single_line(word.text.text().unwrap_or_default())
                        );
                    }
                    let _ = writeln!(output, "<{}>", timestamp(last.end, false));
                } else {
                    let _ = writeln!(
                        output,
                        "{}",
                        single_line(line.text.text().unwrap_or_default())
                    );
                }
                for extra in secondary(line, &options) {
                    let _ = writeln!(output, "[{stamp}]{}", single_line(extra));
                }
            }
        }
        2 => {
            let mut cues = lines
                .iter()
                .filter(|line| {
                    !line
                        .text
                        .text()
                        .unwrap_or_default()
                        .trim_matches(horizontal_space)
                        .is_empty()
                })
                .peekable();
            let mut index = 0;
            while let Some(line) = cues.next() {
                let start = line.time;
                let next = cues.peek().map(|line| line.time);
                let words = borrow_slice(line.words, line.word_count);
                let mut end = words
                    .last()
                    .map(|word| word.end)
                    .filter(|&end| end > start)
                    .or(next)
                    .unwrap_or(start + 4.0);
                if let Some(next) = next {
                    end = end.min(next);
                }
                if track.duration > start {
                    end = end.min(track.duration);
                }
                if end <= start {
                    end = start + 1.0;
                }
                if index > 0 {
                    output.push('\n');
                }
                index += 1;
                let _ = writeln!(
                    output,
                    "{index}\n{} --> {}\n{}",
                    timestamp(start, true),
                    timestamp(end, true),
                    single_line(line.text.text().unwrap_or_default())
                );
                for extra in secondary(line, &options) {
                    let _ = writeln!(output, "{}", single_line(extra));
                }
            }
        }
        _ => {
            if !title.is_empty() {
                output.push_str(title);
                if !artist.is_empty() {
                    let _ = write!(output, " — {artist}");
                }
                output.push_str("\n\n");
            }
            if lines.is_empty() {
                let _ = writeln!(output, "{}", plain_text.text().unwrap_or_default().trim());
            }
            for line in lines {
                let _ = writeln!(
                    output,
                    "{}",
                    single_line(line.text.text().unwrap_or_default())
                );
                for extra in secondary(line, &options) {
                    let _ = writeln!(output, "{}", single_line(extra));
                }
            }
        }
    }
    output
}

unsafe fn secondary<'a>(line: &'a LineView, options: &Options) -> impl Iterator<Item = &'a str> {
    [
        (options.transliteration, line.transliteration),
        (options.translation, line.translation),
    ]
    .into_iter()
    .filter_map(|(enabled, value)| {
        enabled
            .then(|| value.text())
            .flatten()
            .filter(|text| !text.trim().is_empty())
    })
}

fn horizontal_space(character: char) -> bool {
    character.is_whitespace() && !crate::lrc::is_newline(character)
}

fn single_line(text: &str) -> std::borrow::Cow<'_, str> {
    if text.contains(['\r', '\n']) {
        text.replace("\r\n", " ").replace(['\r', '\n'], " ").into()
    } else {
        text.into()
    }
}
