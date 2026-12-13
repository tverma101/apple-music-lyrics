#ifndef C_RUST_BACKEND_H
#define C_RUST_BACKEND_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// UTF-8 strings and blobs are length-delimited. NULL denotes an absent value.
typedef struct {
    const uint8_t *bytes;
    size_t length;
} AMLBytes;

typedef struct {
    AMLBytes text;
    double start;
    double end;
} AMLWord;

typedef struct {
    double time;
    AMLBytes text;
    const AMLWord *words;
    size_t word_count;
    AMLBytes translation;
    AMLBytes transliteration;
} AMLLine;

typedef struct {
    AMLBytes title;
    AMLBytes artist;
    AMLBytes album;
    double duration;
} AMLTrack;

// All views returned through callbacks are borrowed for that call.
typedef void (*AMLLineCallback)(void *, const AMLLine *);
typedef void (*AMLBytesCallback)(void *, AMLBytes);
// Return false to stop visiting cache rows successfully.
typedef bool (*AMLCacheCallback)(void *, bool is_file, AMLBytes);

bool aml_parse_ttml(AMLBytes content, AMLBytes languages,
                    void *context, AMLLineCallback emit, bool *has_timed_spans);
void aml_parse_lrc(AMLBytes content, void *context, AMLLineCallback emit);
void aml_ttml_language(AMLBytes content, void *context, AMLBytesCallback emit);
bool aml_query_cache(const char *database_path, uint32_t limit, void *context,
                     AMLCacheCallback emit, AMLBytesCallback emit_error);

void aml_export_lyrics(const AMLLine *lines, size_t line_count, AMLBytes plain_text,
                       const AMLTrack *track, uint32_t format, bool translation,
                       bool transliteration, void *context, AMLBytesCallback emit);
void aml_export_timestamp(double seconds, bool srt, void *context, AMLBytesCallback emit);
void aml_parse_translation_rows(AMLBytes input, void *context,
                                void (*emit)(void *, AMLBytes original, AMLBytes translation));

typedef struct {
    const AMLBytes *tokens;
    size_t count;
} AMLTokenList;

void aml_translation_cover(AMLTokenList tokens, const AMLTokenList *rows, size_t row_count,
                           void *context, void (*emit)(void *, size_t index));

// Ranks are 0 absent, 1 exact, 2 canonical, 3 transliterated, 4 contained.
// A missing duration delta is NaN. Zero score means rejected.
int32_t aml_catalog_score(uint32_t title, uint32_t artist, uint32_t album,
                          double duration_delta, bool artist_missing, bool localized_artist);

#endif
