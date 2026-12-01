use crate::{Line, Word};
use quick_xml::events::{BytesStart, Event};
use quick_xml::reader::NsReader;
use std::collections::HashMap;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Default)]
struct LineBuilder {
    start: Option<f64>,
    end: Option<f64>,
    key: Option<String>,
    pending: String,
    words: Vec<Word>,
}

struct Span {
    depth: usize,
    start: f64,
    end: Option<f64>,
    text: String,
}

struct TextSet {
    language: String,
    values: HashMap<String, String>,
}

#[derive(Default)]
struct EmbeddedTexts {
    translations: Vec<TextSet>,
    transliterations: Vec<TextSet>,
    current_set: Option<TextSet>,
    current_key: Option<String>,
    current_text: String,
    translation_index: Option<usize>,
    transliteration_index: Option<usize>,
}

impl EmbeddedTexts {
    fn choose(&mut self, languages: &[&str]) {
        self.translation_index = languages.iter().find_map(|preferred| {
            self.translations.iter().position(|set| {
                language_code(&set.language).eq_ignore_ascii_case(language_code(preferred))
            })
        });
        self.transliteration_index = self
            .transliterations
            .iter()
            .position(|set| set.language.to_ascii_lowercase().contains("latn"))
            .or(Some(0));
    }

    fn texts(&self, key: Option<&str>) -> (Option<String>, Option<String>) {
        let lookup =
            |sets: &[TextSet], index: Option<usize>| sets.get(index?)?.values.get(key?).cloned();
        (
            lookup(&self.translations, self.translation_index),
            lookup(&self.transliterations, self.transliteration_index),
        )
    }
}

#[derive(Default)]
struct Parser<'a> {
    languages: &'a [&'a str],
    lines: Vec<Line>,
    has_timed_spans: bool,
    body_depth: Option<usize>,
    line: Option<LineBuilder>,
    spans: Vec<Span>,
    embedded: EmbeddedTexts,
}

impl Parser<'_> {
    fn start(&mut self, element: &BytesStart<'_>, depth: usize) -> Result<()> {
        match element.local_name().as_ref() {
            b"body" => {
                self.body_depth = Some(depth);
                self.embedded.choose(self.languages);
            }
            b"p" if self.body_depth.is_some() => {
                self.line = Some(LineBuilder {
                    start: time(attribute(element, b"begin", false)?.as_deref()),
                    end: time(attribute(element, b"end", false)?.as_deref()),
                    key: attribute(element, b"key", true)?,
                    ..LineBuilder::default()
                });
                self.spans.clear();
            }
            b"span" if self.line.is_some() => {
                if let Some(start) = time(attribute(element, b"begin", false)?.as_deref()) {
                    self.spans.push(Span {
                        depth,
                        start,
                        end: time(attribute(element, b"end", false)?.as_deref()),
                        text: String::new(),
                    });
                }
            }
            b"br" => {
                if let Some(line) = &mut self.line {
                    line.pending.push('\n');
                }
            }
            b"translation" | b"transliteration" if self.body_depth.is_none() => {
                self.embedded.current_set = Some(TextSet {
                    language: attribute(element, b"lang", true)?.unwrap_or_default(),
                    values: HashMap::new(),
                });
            }
            b"text" if self.body_depth.is_none() && self.embedded.current_set.is_some() => {
                self.embedded.current_key = attribute(element, b"for", true)?;
                self.embedded.current_text.clear();
            }
            _ => {}
        }
        Ok(())
    }

    fn end(&mut self, name: &[u8], depth: usize) {
        match name {
            b"body" if self.body_depth == Some(depth) => self.body_depth = None,
            b"p" if self.body_depth.is_some() => {
                if let Some(line) = self.line.take() {
                    self.finish_line(line);
                }
                self.spans.clear();
            }
            b"span" if self.spans.last().is_some_and(|span| span.depth == depth) => {
                if let (Some(span), Some(line)) = (self.spans.pop(), &mut self.line) {
                    let text = normalize_whitespace(&span.text);
                    if !text.is_empty() {
                        let mut pending = normalize_whitespace(&line.pending);
                        pending.push_str(&text);
                        line.pending.clear();
                        line.words.push(Word {
                            text: pending,
                            start: span.start,
                            end: span
                                .end
                                .or(line.end)
                                .unwrap_or(span.start + 0.1)
                                .max(span.start + 0.01),
                        });
                        self.has_timed_spans = true;
                    }
                }
            }
            b"text" if self.body_depth.is_none() => {
                if let (Some(key), Some(set)) = (
                    self.embedded.current_key.take(),
                    &mut self.embedded.current_set,
                ) {
                    let text = normalize_whitespace(&self.embedded.current_text);
                    if !text.trim().is_empty() {
                        set.values.insert(key, text.trim().to_owned());
                    }
                }
                self.embedded.current_text.clear();
            }
            b"translation" | b"transliteration" if self.body_depth.is_none() => {
                if let Some(set) = self
                    .embedded
                    .current_set
                    .take()
                    .filter(|set| !set.values.is_empty())
                {
                    if name == b"translation" {
                        self.embedded.translations.push(set);
                    } else {
                        self.embedded.transliterations.push(set);
                    }
                }
            }
            _ => {}
        }
    }

    fn text(&mut self, text: &str) {
        if self.embedded.current_key.is_some() {
            self.embedded.current_text.push_str(text);
        } else if let Some(span) = self.spans.last_mut() {
            span.text.push_str(text);
        } else if let Some(line) = &mut self.line {
            line.pending.push_str(text);
        }
    }

    fn finish_line(&mut self, mut line: LineBuilder) {
        if let Some(word) = line.words.last_mut() {
            word.text.push_str(&normalize_whitespace(&line.pending));
        } else {
            let text = normalize_whitespace(&line.pending);
            if text.trim().is_empty() {
                return;
            }
            let start = line.start.unwrap_or(0.0);
            line.words.push(Word {
                text: text.trim().to_owned(),
                start,
                end: line.end.unwrap_or(start + 0.2).max(start + 0.01),
            });
        }

        if let Some(first) = line.words.first_mut() {
            let leading = first.text.len() - first.text.trim_start().len();
            first.text.drain(..leading);
        }
        if let Some(last) = line.words.last_mut() {
            last.text.truncate(last.text.trim_end().len());
        }
        line.words.retain(|word| !word.text.is_empty());
        let Some(first) = line.words.first() else {
            return;
        };
        let text: String = line.words.iter().map(|word| word.text.as_str()).collect();
        if text.trim().is_empty() {
            return;
        }
        let (translation, transliteration) = self.embedded.texts(line.key.as_deref());
        self.lines.push(Line {
            time: line.start.unwrap_or(first.start),
            text,
            words: line.words,
            translation,
            transliteration,
        });
    }
}

pub fn parse(content: &str, languages: &[&str]) -> Result<(Vec<Line>, bool)> {
    let mut reader = NsReader::from_str(content);
    reader.config_mut().expand_empty_elements = true;
    let mut parser = Parser {
        languages,
        ..Parser::default()
    };
    let mut depth = 0;
    let mut root_seen = false;

    let invalid = || Box::<dyn std::error::Error>::from("Invalid TTML document");
    loop {
        match reader.read_event()? {
            Event::Start(element) => {
                if depth == 0 && std::mem::replace(&mut root_seen, true) {
                    return Err(invalid());
                }
                depth += 1;
                parser.start(&element, depth)?;
            }
            Event::End(element) => {
                parser.end(element.local_name().as_ref(), depth);
                depth -= 1;
            }
            Event::Text(text) => {
                let text = text.xml10_content()?;
                if depth == 0 && !text.trim().is_empty() {
                    return Err(invalid());
                }
                parser.text(&text);
            }
            Event::CData(text) if depth > 0 => parser.text(&text.xml10_content()?),
            Event::GeneralRef(reference) if depth > 0 => {
                if let Some(character) = reference.resolve_char_ref()? {
                    parser.text(character.encode_utf8(&mut [0; 4]));
                } else {
                    let entity = reference.decode()?;
                    parser.text(
                        quick_xml::escape::resolve_predefined_entity(&entity)
                            .ok_or_else(invalid)?,
                    );
                }
            }
            // TTML uses predefined XML entities and needs no DTD.
            Event::DocType(_) | Event::CData(_) | Event::GeneralRef(_) => return Err(invalid()),
            Event::Eof => break,
            _ => {}
        }
    }
    if depth != 0 || !root_seen {
        return Err(invalid());
    }
    parser
        .lines
        .sort_by(|left, right| left.time.total_cmp(&right.time));
    Ok((parser.lines, parser.has_timed_spans))
}

pub fn language(content: &str) -> Result<Option<String>> {
    let mut reader = NsReader::from_str(content);
    loop {
        match reader.read_event()? {
            Event::Start(element) | Event::Empty(element) => {
                return Ok(attribute(&element, b"xml:lang", false)?
                    .or(attribute(&element, b"lang", false)?));
            }
            Event::Eof | Event::DocType(_) => return Ok(None),
            _ => {}
        }
    }
}

fn attribute(element: &BytesStart<'_>, name: &[u8], any_prefix: bool) -> Result<Option<String>> {
    let mut prefixed = None;
    for value in element.attributes() {
        let value = value?;
        if value.key.as_ref() == name {
            return Ok(Some(
                value
                    .decode_and_unescape_value(element.decoder())?
                    .into_owned(),
            ));
        }
        if any_prefix && value.key.local_name().as_ref() == name && prefixed.is_none() {
            prefixed = Some(
                value
                    .decode_and_unescape_value(element.decoder())?
                    .into_owned(),
            );
        }
    }
    Ok(prefixed)
}

fn time(value: Option<&str>) -> Option<f64> {
    let value = value?.trim();
    let seconds = if let Some(raw) = value.strip_suffix("ms") {
        raw.parse::<f64>().ok()? / 1000.0
    } else if let Some(raw) = value.strip_suffix('s') {
        raw.parse().ok()?
    } else {
        let mut total = 0.0;
        let mut count = 0;
        let mut multiplier = 1.0;
        for raw in value.rsplit(':').filter(|part| !part.is_empty()) {
            count += 1;
            total += raw.parse::<f64>().ok()? * multiplier;
            multiplier *= 60.0;
        }
        if !(1..=3).contains(&count) {
            return None;
        }
        total
    };
    seconds.is_finite().then_some(seconds)
}

fn language_code(identifier: &str) -> &str {
    identifier
        .split(['-', '_'])
        .find(|part| !part.is_empty())
        .unwrap_or("")
}

fn normalize_whitespace(text: &str) -> String {
    let mut result = String::with_capacity(text.len());
    let mut previous_space = false;
    for character in text.chars() {
        let space = character.is_whitespace();
        if !space {
            result.push(character);
        } else if !previous_space {
            result.push(' ');
        }
        previous_space = space;
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_references_cdata_and_utf8() {
        let xml = r#"<tt xml:lang="fr-CA"><body><p begin="1s"><span begin="1s">Cœur &amp; &#x4e16;<![CDATA[界]]></span></p></body></tt>"#;
        let (lines, timed) = parse(xml, &[]).unwrap();
        assert!(timed);
        assert_eq!(lines[0].text, "Cœur & 世界");
        assert_eq!(language(xml).unwrap().as_deref(), Some("fr-CA"));
    }

    #[test]
    fn rejects_malformed_xml_and_external_entities() {
        for xml in [
            "",
            "<tt><body><p>Unclosed",
            "<tt></tt><tt></tt>",
            "<tt><body><p>&unknown;</p></body></tt>",
            r#"<!DOCTYPE tt [<!ENTITY invalid SYSTEM "file:///nonexistent">]><tt><body>&invalid;</body></tt>"#,
        ] {
            assert!(parse(xml, &[]).is_err(), "{xml}");
        }
    }
}
