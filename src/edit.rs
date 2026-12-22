//! Raw and light modes make no extra cloud request.
fn light(input: &str) -> String {
    let mut out = String::new();
    let mut part = String::new();
    for ch in input.trim().chars().chain(std::iter::once('\0')) {
        if "，,。！!？?；;\n\0".contains(ch) {
            let word = part.trim();
            let filler = matches!(word, "呃" | "呃呃" | "嗯" | "嗯嗯" | "额" | "唔");
            if !word.is_empty() && !filler {
                if part.starts_with(char::is_whitespace) && out.ends_with([',', ';', '?', '!']) {
                    out.push(' ');
                }
                out.push_str(word);
                if ch != '\0' {
                    out.push(ch);
                }
            } else if !out.is_empty() && "。！？!?".contains(ch) && out.ends_with(['，', ',']) {
                out.pop();
                out.push(ch);
            }
            part.clear();
        } else {
            part.push(ch);
        }
    }
    if out.is_empty() {
        return input.to_owned();
    }
    if out.ends_with(['，', ',']) {
        out.pop();
    }
    if out
        .chars()
        .last()
        .is_some_and(|c| ('\u{3400}'..='\u{9fff}').contains(&c))
    {
        out.push('。');
    }
    out
}

pub async fn apply(
    mode: &str,
    raw: &str,
    instruction: &str,
    settings: &crate::Settings,
) -> Result<String, String> {
    match mode {
        "raw" => Ok(raw.to_string()),
        "light" => Ok(light(raw)),
        "prompt" => crate::ark::format_text(settings, raw, instruction).await,
        _ => Err("未知的文字处理模式".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_detached_fillers() {
        assert_eq!(
            light("Hello, world! Yes, ESP32."),
            "Hello, world! Yes, ESP32."
        );
        assert_eq!(
            light("嗯，呃，周五不发版，下午3点开会"),
            "周五不发版，下午3点开会。"
        );
        assert_eq!(
            light("嗯哼，这个文件名叫 README.md"),
            "嗯哼，这个文件名叫 README.md"
        );
        assert_eq!(light("嗯。"), "嗯。");
        assert_eq!(light("想想，，怎么办？"), "想想，怎么办？");
    }
    #[tokio::test]
    async fn original_is_untouched() {
        let raw = " 嗯，ESP32-S3 不要重启！\nß 👍";
        assert_eq!(
            apply("raw", raw, "", &crate::Settings::default())
                .await
                .unwrap(),
            raw
        );
        assert!(
            apply("prompt", raw, "", &crate::Settings::default())
                .await
                .is_err()
        );
    }
}
