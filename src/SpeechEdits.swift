import Foundation

/// Sentence-final edits only. Each substitution keeps text already present in the transcript.
enum SpeechEdits {
    private struct Rule {
        let regex: NSRegularExpression
        let replacement: String

        init(_ pattern: String, _ replacement: String = "") {
            regex = try! NSRegularExpression(pattern: pattern)
            self.replacement = replacement
        }

        func apply(_ input: String, restart: Bool = false) -> String {
            let range = NSRange(location: 0, length: input.utf16.count)
            guard restart else {
                return regex.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
            }
            let matches = regex.matches(in: input, range: range)
            guard !matches.isEmpty else { return input }
            let result = NSMutableString(string: input)
            for match in matches.reversed() {
                // A repeated phrase can start a contrasting instruction after a negative.
                let preceding = NSRange(location: 0, length: match.range.location)
                guard contrast.firstMatch(in: input, range: preceding) == nil else { continue }
                result.replaceCharacters(
                    in: match.range,
                    with: regex.replacementString(
                        for: match, in: input, offset: 0, template: replacement))
            }
            return result as String
        }
    }

    // Quoted speech, command lines, URLs and literal transcription requests take priority.
    // Literal speech must bypass a separate chat request, including one that
    // could strip the quotes or the instruction before local cleanup runs.
    private static let verbatim = try! NSRegularExpression(
        pattern:
            #"[“”「」『』"‘’《》]|原话|逐字|原样|原封不动|照着念|(?:这句|这段|原文|原句|原意)(?:话|文字)?(?:要|请|需要)?保留|保留(?:这句|原文|原句|原意|引号|标点)|一字不改|照原文|(?<![A-Za-z])'[^'\n]+'(?![A-Za-z])"#
    )

    static func preserveWording(_ text: String) -> Bool {
        verbatim.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private static let literal = try! NSRegularExpression(
        pattern:
            #"[/\\@_#\x60\n\r]|保留|字符串|命令|代码里|文件名|账号|密码|输入法练习|口头禅|语气词|这个字|这个词|[a-zA-Z0-9]\.[a-zA-Z]"#
    )
    private static let pause = #"[，,、… \t]{0,5}"#
    private static let boundary = #"(?:^|(?<=[，,、。！？；… \t]))"#
    private static let next = #"(?=[\p{Han}a-zA-Z0-9])"#
    private static let starts = #"(?=我{1,5}想|我们|我觉得|我打算|你帮|请|先把|帮我|打开|把这|明天|今天|你看)"#

    // Reuse the same guard with and without a leading hesitation. In an object
    // contrast or a choice, 那个 can be the item the user wants to keep or return.
    private static let fillerThat =
        #"那个(?![^\n]{0,96}这个)(?![，,、… \t]{0,5}(?:我想(?:要|买|留|保留|选|拿|退|换|卖)|你帮我挑))"#

    private static let hesitation = [
        Rule(boundary + #"呃"# + pause + "(?:" + fillerThat + "|就是)" + pause + #"(?:就是说|就是)"# + pause + starts),
        // "嗯，就这么办" can be an answer. Only discard a leading 嗯 before a clear restart.
        Rule(boundary + #"(?:呃{1,3}|嗯)[，,、… \t]{1,5}(?:"# + fillerThat + "|就是|就是说)" + pause + starts),
        Rule(#"(我想|我觉得|你看)啊[，,、… \t]{1,5}(?:嗯|呃)[，,、… \t]{1,5}"# + next, "$1"),
        // Inside an unfinished phrase, keep the surrounding words and join the two halves.
        Rule(
            #"(我觉得|我想|我想说|我们想|帮我|把|我准备|我打算|给我|这个|那个|就是|请|你先|我先|我们先)"# + pause
                + #"(?:(?:呃{1,3}|嗯)"# + pause + #"){1,3}(?![嗯呃])"# + next, "$1"),
        Rule(boundary + #"嗯[，,、… \t]{1,5}(?:呃{1,3}[，,、… \t]{1,5})?"# + starts),
        // Leave a hesitation beside a correction marker for the paired-value check.
        Rule(boundary + #"呃{1,3}[，,、 \t]{1,5}(?!不对|我?说错了)"# + next),
        Rule(boundary + #"呃{1,3}"# + starts),
        Rule(#"(我觉得|我想说|我认为|你看)啊[，,、… \t]{1,5}(?=这个|这件|这次|那个|我们|现在|还是|可以|应该)"#, "$1"),
        Rule("^(?:" + fillerThat + #"|就是说)[，,、… \t]{1,5}(?!我想(?:要|买|留|保留|选|拿)|你帮我挑)"# + starts),
    ]

    private static let contrast = try! NSRegularExpression(
        pattern: #"(?:(?<!能)不(?!对|然)|没|别|勿|禁止|拒绝|反对)[^。！？!?；;]{0,64}$|[和与或]$"#)

    private static let restarts = [
        Rule(
            boundary
                + #"((?:这个|那个|这份|那份)(?:程序|软件|项目|文件|报告|问题|版本|方案|应用|功能|文档|代码))[，,、… \t]{1,5}\1(?=今天|现在|之前|还有|刚才|能否|可以|能不|怎么|要|是|帮我)"#,
            "$1"),
        Rule(#"([这那])(?:"# + pause + #"\1){1,3}(?=个|次|份|样|种|些|件|里|边|两)"#, "$1"),
        Rule(#"(就是)[，,、… \t]*\1(?=要|想|希望|准备|打算)"#, "$1"),
        // Select a complete restart, not an arbitrary repeated character ("好好", "试试看").
        Rule(
            boundary + #"([我你他她])(?:"# + pause
                + #"\1){1,4}(?=[们想要看先说还在刚今明会能是来去帮把让这有给用再可得不没已最现写前发也只听上下正跟猜从打]|准备|觉得|建议|希望|需要|计划|喜欢|当时|平时|之前|遇到)"#,
            "$1"),
        Rule(
            #"(?<!说|写|问|提到)(我想|我们想|我觉得|我打算|我准备|我们|你帮我|帮我|我希望|我需要|能不能|能否|我想把|请把|你把|然后|就是说|要不然|看一下|检查一下|试一下|能不能帮我)(?:"#
                + pause
                + #"\1){1,3}(?![^，。！？]{1,18}的结果就)(?=打算|准备|订|看|去|再|先|现在|试|买|做|问|请|要|把|给|用|让|说|这个|这次|这件|那个|我|你|他|明天|今天|能|可|应该|还是|打开|检查|改|写|提交|发|安装|下载|帮|需要|讲|处理|对照|调|查)"#,
            "$1"),
        Rule(
            // 现在在、用用这个、发给给我送货的人 are all valid. Avoid single-verb deduplication.
            #"(?<![0-9零〇一二两三四五六七八九十百千万半几每这那][ \t]{0,2})(把)(?:"# + pause
                + #"\1){1,3}(?![^，。！？]{1,14}的(?:人|同事|同学|朋友))(?=这|那|我的|你的|刚才|今天|明天|文件|电脑|手机|本机|我们|他们|[A-Za-z])"#,
            "$1"),
        Rule(
            #"(这个|那个|这些|那些|这种|那种|这份|那份)(?:"# + pause
                + #"\1){1,3}(?=文件|窗口|问题|方案|软件|工具|功能|项目|程序|地方|版本|模型|设置|目录|时间|事情|事儿|报告|图片|表格|情况|方式|内容|方法|词|名字|语音|录音|结果|应用|界面|输入框|代码|系统|东西|电脑|手机|页面|文档|任务|产品|需求|效果|想法|按钮|[A-Za-z])"#,
            "$1"),
    ]

    // Remove 啊 only from a parallel enumeration. Keep ordinary sentence-final particles.
    private static let list = Rule(
        #"([\p{Han}]{2,8})(?<!好|对|行|是|呀|来|去)啊([，,、])([\p{Han}]{2,6})(?<!好|对|行|是|呀|来|去)啊([，,、])([\p{Han}]{2,6})(?<!好|对|行|是|呀|来|去)啊(?=[，,、]|都|包括|做得|做的)"#,
        "$1$2$3$4$5")

    static func warmUp() {
        _ = clean("我我想，呃，周三下午三点，不对，四点开会。")
        _ = list
    }

    static func canEdit(_ raw: String) -> Bool {
        !raw.isEmpty && raw.utf8.count <= 4096 && !preserveWording(raw)
            && literal.firstMatch(in: raw, range: NSRange(location: 0, length: raw.utf16.count)) == nil
    }

    static func clean(_ raw: String) -> String {
        guard canEdit(raw) else { return raw }
        var text = raw
        if text.contains("呃") || text.contains("嗯") || text.contains("啊") || text.contains("那个")
            || text.contains("就是说")
        {
            for rule in hesitation { text = rule.apply(text) }
            if text.contains("啊")
                && (text.contains("、") || text.contains("包括") || text.contains("比如") || text.contains("这种"))
            {
                text = list.apply(text)
            }
        }
        for rule in restarts { text = rule.apply(text, restart: true) }
        if text.contains("不对") || text.contains("说错了") {
            text = SpokenCorrection.apply(text)
        }
        return text.isEmpty ? raw : text
    }
}
