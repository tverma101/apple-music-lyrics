mod export;
mod lrc;
mod matching;
mod ttml;

use rusqlite::{Connection, OpenFlags};
use std::ffi::{c_char, c_void, CStr};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;
use std::{ptr, slice, str};

struct Line {
    time: f64,
    text: String,
    words: Vec<Word>,
    translation: Option<String>,
    transliteration: Option<String>,
}

struct Word {
    text: String,
    start: f64,
    end: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Bytes {
    bytes: *const u8,
    length: usize,
}

impl Bytes {
    fn new(bytes: &[u8]) -> Self {
        Self {
            bytes: bytes.as_ptr(),
            length: bytes.len(),
        }
    }

    fn optional(value: Option<&str>) -> Self {
        value.map_or(
            Self {
                bytes: ptr::null(),
                length: 0,
            },
            |value| Self::new(value.as_bytes()),
        )
    }

    unsafe fn text<'a>(&self) -> Option<&'a str> {
        str::from_utf8(borrow_slice(self.bytes, self.length)).ok()
    }
}

#[repr(C)]
pub struct WordView {
    text: Bytes,
    start: f64,
    end: f64,
}

#[repr(C)]
pub struct LineView {
    time: f64,
    text: Bytes,
    words: *const WordView,
    word_count: usize,
    translation: Bytes,
    transliteration: Bytes,
}

type LineCallback = extern "C" fn(*mut c_void, *const LineView);
type BytesCallback = extern "C" fn(*mut c_void, Bytes);
type CacheCallback = extern "C" fn(*mut c_void, bool, Bytes) -> bool;

// Callers provide valid pointers for the duration of each synchronous call.
unsafe fn borrow_slice<'a, T>(data: *const T, length: usize) -> &'a [T] {
    if length == 0 {
        &[]
    } else {
        slice::from_raw_parts(data, length)
    }
}

fn emit_lines(lines: &[Line], context: *mut c_void, emit: LineCallback) {
    let mut words = Vec::new();
    for line in lines {
        words.clear();
        words.extend(line.words.iter().map(|word| WordView {
            text: Bytes::new(word.text.as_bytes()),
            start: word.start,
            end: word.end,
        }));
        let view = LineView {
            time: line.time,
            text: Bytes::new(line.text.as_bytes()),
            words: words.as_ptr(),
            word_count: words.len(),
            translation: Bytes::optional(line.translation.as_deref()),
            transliteration: Bytes::optional(line.transliteration.as_deref()),
        };
        emit(context, &view);
    }
}

/// # Safety
/// Inputs and the output flag must be valid for the call. Views expire after each callback.
#[no_mangle]
pub unsafe extern "C" fn aml_parse_ttml(
    content: Bytes,
    languages: Bytes,
    context: *mut c_void,
    emit: LineCallback,
    has_timed_spans: *mut bool,
) -> bool {
    let Some(content) = content.text() else {
        return false;
    };
    let languages: Vec<_> = languages.text().unwrap_or_default().lines().collect();
    let Ok((lines, timed)) = ttml::parse(content, &languages) else {
        return false;
    };
    has_timed_spans.write(timed);
    emit_lines(&lines, context, emit);
    true
}

/// # Safety
/// Input must be valid for the call. Views expire after each callback.
#[no_mangle]
pub unsafe extern "C" fn aml_parse_lrc(content: Bytes, context: *mut c_void, emit: LineCallback) {
    if let Some(content) = content.text() {
        emit_lines(&lrc::parse(content), context, emit);
    }
}

/// # Safety
/// Input must be valid for the call. Views expire after the callback.
#[no_mangle]
pub unsafe extern "C" fn aml_ttml_language(
    content: Bytes,
    context: *mut c_void,
    emit: BytesCallback,
) {
    if let Some(language) = content
        .text()
        .and_then(|text| ttml::language(text).ok().flatten())
    {
        emit(context, Bytes::new(language.as_bytes()));
    }
}

/// # Safety
/// The path must be a valid NUL-terminated filesystem path. Views expire after each callback.
/// Returning false from the row callback stops iteration successfully.
#[no_mangle]
pub unsafe extern "C" fn aml_query_cache(
    database_path: *const c_char,
    limit: u32,
    context: *mut c_void,
    emit: CacheCallback,
    emit_error: BytesCallback,
) -> bool {
    let path = Path::new(std::ffi::OsStr::from_bytes(
        CStr::from_ptr(database_path).to_bytes(),
    ));
    let result = query_cache(path, limit, |is_file, bytes| {
        emit(context, is_file, Bytes::new(bytes))
    });
    if let Err(error) = result {
        emit_error(context, Bytes::new(error.to_string().as_bytes()));
        return false;
    }
    true
}

fn query_cache(
    path: &Path,
    limit: u32,
    mut emit: impl FnMut(bool, &[u8]) -> bool,
) -> rusqlite::Result<()> {
    let connection = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    connection.busy_timeout(std::time::Duration::ZERO)?;
    let mut statement = connection.prepare(
        "SELECT d.isDataOnFS, CAST(d.receiver_data AS BLOB)
         FROM cfurl_cache_response r
         JOIN cfurl_cache_receiver_data d USING(entry_ID)
         WHERE r.request_key LIKE '%syllable-lyrics%'
         ORDER BY r.time_stamp DESC
         LIMIT ?1",
    )?;
    let mut rows = statement.query([limit])?;
    while let Some(row) = rows.next()? {
        let (Ok(storage), Ok(payload)) = (row.get::<_, i32>(0), row.get_ref(1)?.as_blob()) else {
            continue;
        };
        if (storage == 0 || storage == 1) && !payload.is_empty() && !emit(storage == 1, payload) {
            break;
        }
    }
    Ok(())
}

/// # Safety
/// All input views must remain valid for the call. Output expires after the callback.
#[no_mangle]
pub unsafe extern "C" fn aml_export_lyrics(
    lines: *const LineView,
    line_count: usize,
    plain_text: Bytes,
    track: *const export::TrackView,
    format: u32,
    translation: bool,
    transliteration: bool,
    context: *mut c_void,
    emit: BytesCallback,
) {
    let output = export::format(
        borrow_slice(lines, line_count),
        plain_text,
        &*track,
        format,
        export::Options {
            translation,
            transliteration,
        },
    );
    emit(context, Bytes::new(output.as_bytes()));
}

/// # Safety
/// Output expires after the callback.
#[no_mangle]
pub unsafe extern "C" fn aml_export_timestamp(
    seconds: f64,
    srt: bool,
    context: *mut c_void,
    emit: BytesCallback,
) {
    let output = export::timestamp(seconds, srt);
    emit(context, Bytes::new(output.as_bytes()));
}

/// # Safety
/// Input must be valid for the call. Both views expire after each callback.
#[no_mangle]
pub unsafe extern "C" fn aml_parse_translation_rows(
    input: Bytes,
    context: *mut c_void,
    emit: extern "C" fn(*mut c_void, Bytes, Bytes),
) {
    let Some(input) = input.text() else { return };
    for line in input.split(lrc::is_newline) {
        let trimmed = line.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        // Prefer the explicit separator even if the lyric itself has an equals sign.
        if let Some((original, translation)) =
            line.split_once(" = ").or_else(|| line.split_once('='))
        {
            let translation = translation.trim();
            if !original.trim().is_empty() && !translation.is_empty() {
                emit(
                    context,
                    Bytes::new(original.as_bytes()),
                    Bytes::new(translation.as_bytes()),
                );
            }
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct TokenList {
    tokens: *const Bytes,
    count: usize,
}

impl TokenList {
    unsafe fn strings<'a>(self) -> Vec<&'a str> {
        borrow_slice(self.tokens, self.count)
            .iter()
            .map(|value| value.text().unwrap_or_default())
            .collect()
    }
}

/// # Safety
/// All input views must remain valid until the call returns.
#[no_mangle]
pub unsafe extern "C" fn aml_translation_cover(
    tokens: TokenList,
    rows: *const TokenList,
    row_count: usize,
    context: *mut c_void,
    emit: extern "C" fn(*mut c_void, usize),
) {
    let rows: Vec<_> = borrow_slice(rows, row_count)
        .iter()
        .map(|row| row.strings())
        .collect();
    if let Some(indices) = matching::translation_cover(&tokens.strings(), &rows) {
        for index in indices {
            emit(context, index);
        }
    }
}

#[no_mangle]
pub extern "C" fn aml_catalog_score(
    title: u32,
    artist: u32,
    album: u32,
    duration_delta: f64,
    artist_missing: bool,
    localized_artist: bool,
) -> i32 {
    matching::catalog_score(
        title as usize,
        artist as usize,
        album as usize,
        duration_delta,
        artist_missing,
        localized_artist,
    )
}
