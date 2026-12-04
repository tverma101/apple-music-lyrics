#[derive(Clone, Copy)]
struct Cover {
    edits: usize,
    rows: usize,
    row: usize,
    end: usize,
}

/// Finds an ordered cover of the lyrics using rows from the translation file.
pub fn translation_cover(tokens: &[&str], rows: &[Vec<&str>]) -> Option<Vec<usize>> {
    let count = tokens.len();
    if count < 2 || rows.is_empty() {
        return None;
    }
    let budget = count / 5;
    let mut best = vec![None; count + 1];
    best[count] = Some(Cover {
        edits: 0,
        rows: 0,
        row: 0,
        end: count,
    });
    let mut distance = Distance::default();

    for start in (0..count).rev() {
        for (row, words) in rows.iter().enumerate() {
            let first = (start + 1).max((start + words.len()).saturating_sub(budget));
            let last = count.min(start + words.len() + budget);
            for end in first..=last {
                let Some(rest) = best[end] else { continue };
                let Some(edits) = distance.measure(&tokens[start..end], words, budget - rest.edits)
                else {
                    continue;
                };
                let candidate = Cover {
                    edits: rest.edits + edits,
                    rows: rest.rows + 1,
                    row,
                    end,
                };
                if best[start]
                    .is_none_or(|old| (candidate.edits, candidate.rows) < (old.edits, old.rows))
                {
                    best[start] = Some(candidate);
                }
            }
        }
    }

    let mut position = 0;
    let mut indices = Vec::new();
    while position < count {
        let step = best[position]?;
        indices.push(step.row);
        position = step.end;
    }
    Some(indices)
}

#[derive(Default)]
struct Distance {
    previous: Vec<usize>,
    current: Vec<usize>,
}

impl Distance {
    fn measure(&mut self, left: &[&str], right: &[&str], limit: usize) -> Option<usize> {
        if right.is_empty() || left.len().abs_diff(right.len()) > limit {
            return None;
        }
        self.previous.clear();
        self.previous.extend(0..=right.len());
        self.current.resize(right.len() + 1, 0);
        for (i, &left_word) in left.iter().enumerate() {
            self.current[0] = i + 1;
            let mut row_min = i + 1;
            for (j, &right_word) in right.iter().enumerate() {
                let substitution =
                    self.previous[j] + usize::from(!same_word(left_word, right_word));
                let cell = substitution
                    .min(self.previous[j + 1] + 1)
                    .min(self.current[j] + 1);
                self.current[j + 1] = cell;
                row_min = row_min.min(cell);
            }
            if row_min > limit {
                return None;
            }
            std::mem::swap(&mut self.previous, &mut self.current);
        }
        let edits = self.previous[right.len()];
        (edits <= limit).then_some(edits)
    }
}

fn same_word(left: &str, right: &str) -> bool {
    if left == right {
        return true;
    }
    // An elided word can match its full form, for example “j” and “je”.
    let elision = |short: &str, full: &str| {
        full.starts_with(short) && short.chars().count() == 1 && full.chars().count() <= 3
    };
    elision(left, right) || elision(right, left)
}

pub fn catalog_score(
    title: usize,
    artist: usize,
    album: usize,
    duration_delta: f64,
    artist_missing: bool,
    localized_artist: bool,
) -> i32 {
    let strong = |rank| (1..=3).contains(&rank);
    let artist_trusted = strong(artist);
    let album_trusted = strong(album);
    let tight = duration_delta <= 2.0;
    let near = duration_delta <= 5.0;
    if duration_delta.is_finite() && duration_delta > 12.0 {
        return 0;
    }
    let accepted = match title {
        1 | 2 => artist_trusted || (tight && (localized_artist || artist_missing || album_trusted)),
        3 => tight && (artist_trusted || album_trusted),
        4 => near && artist_trusted,
        _ => false,
    };
    if !accepted {
        return 0;
    }

    let mut score = [0, 100, 95, 80, 45][title];
    if artist_trusted {
        score += [0, 45, 42, 35][artist];
    } else if localized_artist {
        score += 10;
    } else if !artist_missing {
        score -= 40;
    }
    if album_trusted {
        score += [0, 20, 18, 12][album];
    }
    if tight {
        score += 40;
    } else if near {
        score += 25;
    } else if duration_delta.is_finite() {
        score += 5;
    }
    score
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prefers_one_exact_row_over_two_equal_matches() {
        let rows = vec![vec!["a"], vec!["b"], vec!["a", "b"]];
        assert_eq!(translation_cover(&["a", "b"], &rows), Some(vec![2]));
        assert_eq!(translation_cover(&["a", "z"], &rows), None);
    }

    #[test]
    fn rejects_metadata_duration_conflicts() {
        assert_eq!(catalog_score(1, 1, 1, 12.5, false, false), 0);
        assert_eq!(catalog_score(1, 1, 1, 0.5, false, false), 205);
        assert_eq!(catalog_score(1, 0, 0, f64::NAN, false, false), 0);
    }
}
