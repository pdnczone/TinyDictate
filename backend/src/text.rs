use tinyasr::Word;

pub fn append(out: &mut String, words: Vec<Word>) {
    for w in words {
        if w.text.is_empty() {
            continue;
        }
        if !w.join && !out.is_empty() && !out.ends_with('\n') && !w.text.starts_with('\n') {
            out.push(' ')
        }
        out.push_str(&w.text);
    }
}

fn clean(input: &str, enabled: bool) -> String {
    if !enabled {
        return input.trim().to_owned();
    }
    let mut out = String::with_capacity(input.len());
    let mut space = false;
    let mut chars = input.trim().chars().peekable();
    while let Some(c) = chars.next() {
        let c = match c {
            'ي' | 'ى' => 'ی',
            'ك' => 'ک',
            other => other,
        };
        if c == '\n' {
            out.push(c);
            space = false;
            continue;
        }
        if c.is_whitespace() {
            space = true;
            continue;
        }
        if c == '\u{200c}' {
            if !out.is_empty() && !out.ends_with(['\n', '\u{200c}']) {
                out.push(c)
            }
            space = false;
            continue;
        }
        let punct = matches!(c, '،' | '.' | '؟' | '!' | ':' | '؛');
        if space && !punct && !out.ends_with(['\n', '\u{200c}']) {
            out.push(' ')
        }
        // Keep decimal points, domains, times, URLs and initials intact.
        space = punct && !matches!(c, '.' | ':');
        if matches!(c, '.' | ':')
            && chars
                .peek()
                .is_some_and(|x| matches!(x, 'آ'..='ی') && x.is_alphabetic())
        {
            space = true
        }
        out.push(c)
    }
    out
}

fn word(c: char) -> bool {
    c.is_alphanumeric()
        || matches!(c,'_'|'\u{200c}'|'\u{200d}'|'\u{064b}'..='\u{065f}'|'\u{0670}'|'\u{0300}'..='\u{036f}')
}

pub struct Rules {
    pairs: Vec<(String, String)>,
    pub context: Vec<String>,
}
impl Rules {
    pub fn parse(tsv: &str, cleanup: bool) -> Self {
        let mut pairs = Vec::new();
        let mut context = Vec::new();
        for line in tsv.lines() {
            let (term, repl) = line.split_once('\t').unwrap_or((line, ""));
            let term = clean(term, cleanup);
            let repl = repl.trim();
            if term.is_empty() {
                continue;
            }
            if repl.is_empty() {
                context.push(term)
            } else {
                context.push(repl.to_owned());
                pairs.push((term, repl.to_owned()))
            }
        }
        pairs.sort_by_key(|(t, _)| std::cmp::Reverse(t.len()));
        Self { pairs, context }
    }
    pub fn phrases(&self) -> Vec<&str> {
        self.context.iter().map(String::as_str).collect()
    }
    pub fn apply(&self, input: &str, cleanup: bool) -> String {
        let s = clean(input, cleanup);
        if self.pairs.is_empty() {
            return s;
        }
        let mut out = String::with_capacity(s.len());
        let mut last = 0;
        for (i, _) in s.char_indices() {
            if i < last || s[..i].ends_with(word) {
                continue;
            }
            let tail = &s[i..];
            for (term, repl) in &self.pairs {
                let Some(candidate) = tail.get(..term.len()) else {
                    continue;
                };
                if !tail[term.len()..].starts_with(word)
                    && (candidate.eq_ignore_ascii_case(term)
                        || (!term.is_ascii()
                            && candidate
                                .chars()
                                .flat_map(char::to_lowercase)
                                .eq(term.chars().flat_map(char::to_lowercase))))
                {
                    out.push_str(&s[last..i]);
                    out.push_str(repl);
                    last = i + term.len();
                    break;
                }
            }
        }
        out.push_str(&s[last..]);
        out
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn polish() {
        assert_eq!(
            clean("  كي  ،على !چرا ؟\n می ‌‌ روم .بعد 3.14 12:45 ", true),
            "کی، علی! چرا؟\nمی‌روم. بعد 3.14 12:45"
        );
        assert_eq!(clean("می ناب", true), "می ناب");
    }
    #[test]
    fn dictionary() {
        let r = Rules::parse(
            "تیتری\tX\nتیتری کد\tT3 Code\nتیتریکود\tT3 Code\nگیت‌هاب\tGitHub\nترنسکایپ\tترنسکرایب\ncode\tZ\nabc\tQ",
            true,
        );
        assert_eq!(
            r.apply(
                "تیتری کد تیتریکود گیت‌هاب ترنسکایپ CODE abcD AbC تیتریکودی",
                true
            ),
            "T3 Code T3 Code GitHub ترنسکرایب Z abcD Q تیتریکودی"
        );
    }
}
