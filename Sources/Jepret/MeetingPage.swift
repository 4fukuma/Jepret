import Foundation

/// Mengubah rangkuman.md menjadi rangkuman.html: satu file mandiri, tanpa panggilan API tambahan.
enum MeetingPage {
    private struct Section {
        let title: String
        var lines: [String] = []
        var id: String { title.lowercased().filter { $0.isLetter || $0 == " " }.replacingOccurrences(of: " ", with: "-") }
    }

    private struct Bullet {
        var text: String
        var children: [String] = []
    }

    /// Tulis rangkuman.html di samping rangkuman.md.
    static func write(folder: URL) throws -> URL {
        let markdown = try String(contentsOf: folder.appendingPathComponent("rangkuman.md"), encoding: .utf8)
        let url = folder.appendingPathComponent("rangkuman.html")
        try render(markdown, folderName: folder.lastPathComponent, screens: ScreenInfo.loadAll(folder: folder))
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let screenTitle = "Yang Terlihat di Layar"

    static func render(_ markdown: String, folderName: String, screens: [ScreenInfo] = []) -> String {
        var sections: [Section] = []
        var meta = ""
        for line in markdown.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                sections.append(Section(title: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)))
            } else if sections.isEmpty {
                if line.hasPrefix("_"), line.hasSuffix("_") { meta = String(line.dropFirst().dropLast()) }
            } else {
                sections[sections.count - 1].lines.append(line)
            }
        }

        let title = heading(folderName)
        let stats = sections.first { $0.title == "Angka Kunci" }
        // Yang perlu ditindaklanjuti tampil lebih dulu daripada detail pembahasan.
        let order = ["Ringkasan", "Keputusan", "Yang Harus Dikerjakan", "Poin Penting", screenTitle, "Pertanyaan Terbuka"]
        // Rangkuman lama / tanpa bagian layar tapi ada rekaman layar: tetap tampilkan galeri gambar kunci.
        if screens.contains(where: { !$0.frames.isEmpty }), !sections.contains(where: { $0.title == screenTitle }) {
            sections.append(Section(title: screenTitle))
        }
        let shown = sections.filter { $0.title != "Angka Kunci" }.enumerated().sorted {
            (order.firstIndex(of: $0.element.title) ?? order.count, $0.offset)
                < (order.firstIndex(of: $1.element.title) ?? order.count, $1.offset)
        }.map(\.element)
        let nav = shown.map { "<a href=\"#\($0.id)\">\(escape($0.title))</a>" }.joined(separator: "\n")
        let body = shown.map { section -> String in
            let content: String
            switch section.title {
            case "Ringkasan": content = (stats.map(statsHTML) ?? "") + paragraphs(section.lines)
            case "Keputusan": content = plainList(section.lines, cls: "decisions")
            case "Yang Harus Dikerjakan": content = tasksHTML(section.lines)
            case "Pertanyaan Terbuka": content = plainList(section.lines, cls: "questions")
            case screenTitle: content = screenHTML(section.lines, screens: screens)
            default: content = pointsHTML(section.lines)
            }
            return "<section id=\"\(section.id)\">\n<h2>\(escape(section.title))</h2>\n\(content)\n</section>"
        }.joined(separator: "\n\n")

        return template
            .replacingOccurrences(of: "{{TITLE}}", with: escape(title))
            .replacingOccurrences(of: "{{META}}", with: escape(meta))
            .replacingOccurrences(of: "{{NAV}}", with: nav)
            .replacingOccurrences(of: "{{KEY}}", with: escape(folderName))
            .replacingOccurrences(of: "{{BODY}}", with: body)
    }

    /// "Meeting 2026-10-31 jam 09.02" → "Meeting 31 Oktober 2026, 09.02 WIB".
    private static func heading(_ folderName: String) -> String {
        let months = ["Januari", "Februari", "Maret", "April", "Mei", "Juni", "Juli", "Agustus",
                      "September", "Oktober", "November", "Desember"]
        guard let m = folderName.firstMatch(of: #/(\d{4})-(\d{2})-(\d{2}) jam (\d{2}\.\d{2})/#),
              let month = Int(m.2), (1...12).contains(month), let day = Int(m.3) else { return folderName }
        return "Meeting \(day) \(months[month - 1]) \(m.1), \(m.4) WIB"
    }

    private static func bullets(_ lines: [String]) -> [Bullet] {
        var result: [Bullet] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") else {
                if !trimmed.isEmpty, let last = result.indices.last { result[last].text += " " + trimmed }
                continue
            }
            let text = String(trimmed.dropFirst(2))
            if line.hasPrefix(" "), let last = result.indices.last {
                result[last].children.append(text)
            } else {
                result.append(Bullet(text: text))
            }
        }
        return result
    }

    private static func paragraphs(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.enumerated().map { i, line in
            if line.count > 2, line.hasPrefix("*"), line.hasSuffix("*"), !line.hasPrefix("**") {
                return "<p class=\"note\">\(inline(String(line.dropFirst().dropLast())))</p>"
            }
            return "<p class=\"\(i == 0 ? "lead" : "text")\">\(inline(line))</p>"
        }.joined(separator: "\n")
    }

    private static func statsHTML(_ section: Section) -> String {
        let tiles = bullets(section.lines).prefix(4).compactMap { bullet -> String? in
            guard let colon = bullet.text.firstIndex(of: ":") else { return nil }
            let label = String(bullet.text[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(bullet.text[bullet.text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let negative = value.hasPrefix("-") || value.hasPrefix("−") || value.lowercased().hasPrefix("minus")
            return "<div class=\"stat\(negative ? " bad" : "")\"><span>\(escape(label))</span><b>\(escape(value))</b></div>"
        }
        return tiles.isEmpty ? "" : "<div class=\"stats\">\(tiles.joined())</div>\n"
    }

    private static func plainList(_ lines: [String], cls: String) -> String {
        let items = bullets(lines).map { "<li>\(inline($0.text))\(childList($0.children))</li>" }.joined(separator: "\n")
        return items.isEmpty ? paragraphs(lines) : "<ul class=\"\(cls)\">\n\(items)\n</ul>"
    }

    private static func childList(_ children: [String]) -> String {
        children.isEmpty ? "" : "<ul>" + children.map { "<li>\(inline($0))</li>" }.joined() + "</ul>"
    }

    /// Poin yang diawali "**Judul:**" jadi blok berjudul; sisanya tetap kalimat biasa.
    private static func pointsHTML(_ lines: [String]) -> String {
        let items = bullets(lines).map { bullet -> String in
            var heading: String?
            var rest = bullet.text
            if let m = bullet.text.wholeMatch(of: #/\*\*(.+?):?\*\*:?\s*(.*)/#) {
                heading = String(m.1).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                rest = String(m.2)
            }
            let head = heading.map { "<h3>\(inline($0))</h3>" } ?? ""
            let text = rest.isEmpty ? "" : "<p>\(inline(rest))</p>"
            return "<div class=\"item\">\(head)\(text)\(childList(bullet.children))</div>"
        }.joined(separator: "\n")
        return items.isEmpty ? paragraphs(lines) : "<div class=\"cols\">\n\(items)\n</div>"
    }

    private static func tasksHTML(_ lines: [String]) -> String {
        var names: [String] = []
        let rows = bullets(lines).enumerated().map { i, bullet -> String in
            let text = bullet.text.replacing(#/^\[[ xX]\]\s*/#, with: "")
            var what: [String] = [], pic = "", due = ""
            for part in text.components(separatedBy: " — ") {
                let lower = part.lowercased()
                if lower.hasPrefix("pic:") { pic = String(part.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
                else if lower.hasPrefix("tenggat:") { due = String(part.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
                else { what.append(part) }
            }
            let tags = people(pic)
            for t in tags where !names.contains(t) { names.append(t) }
            let picOpen = pic.isEmpty || pic.lowercased() == "belum disebut"
            let dueOpen = due.isEmpty || due.lowercased() == "belum disebut"
            return """
            <li data-tags="\(escape(tags.joined(separator: "|")))"><label><input type="checkbox" data-index="\(i)">\
            <span class="what">\(inline(what.joined(separator: " — ")))</span>\
            <span class="who"><b\(picOpen ? " class=\"open\"" : "")>\(picOpen ? "PIC belum disebut" : escape(pic))</b>\
            <span\(dueOpen ? " class=\"open\"" : "")>\(dueOpen ? "Tenggat belum disebut" : escape(due))</span></span></label></li>
            """
        }
        let filters = (["Semua tugas"] + names).enumerated().map { i, name in
            "<button type=\"button\" data-name=\"\(i == 0 ? "" : escape(name))\" aria-pressed=\"\(i == 0)\">\(escape(name))</button>"
        }.joined()
        return """
        <div class="head"><span class="progress" id="progress"></span></div>
        <div class="filters" id="filters" role="group" aria-label="Saring menurut PIC">\(filters)</div>
        <ul class="tasks" id="tasks">
        \(rows.joined(separator: "\n"))
        </ul>
        <p class="note">Centang tersimpan di browser ini saja.</p>
        """
    }

    /// Momen layar: gambar kunci terdekat dengan menitnya + tautan ke detik itu di video layarnya.
    /// Menit dari Claude = detik di layar.mp4; layar lain digeser sesuai audioLead masing-masing.
    private static func screenHTML(_ lines: [String], screens all: [ScreenInfo]) -> String {
        let screens = all.filter { !$0.frames.isEmpty }
        guard let main = screens.first else { return pointsHTML(lines) }
        let many = all.count > 1
        let base = all.first?.audioLead ?? 0
        func card(_ screen: ScreenInfo, _ frame: ScreenFrame, time: String, text: String) -> String {
            let at = max(0, Int(frame.seconds))
            let tag = many ? "<span class=\"screen\">\(escape(screen.title))</span> " : ""
            return "<figure class=\"shot\"><a href=\"\(screen.videoFile)#t=\(at)\" title=\"Putar \(screen.videoFile) dari \(escape(time))\">"
                + "<img src=\"\(screen.framesDir)/\(escape(frame.file))\" alt=\"\(escape(screen.title)) di menit \(escape(time))\" loading=\"lazy\"></a>"
                + "<figcaption><time>\(escape(time))</time>\(tag)\(text.isEmpty ? "" : " " + inline(text))</figcaption></figure>"
        }
        var cards: [String] = []
        for bullet in bullets(lines) {
            guard let m = bullet.text.firstMatch(of: #/\[?(-?\d{1,2}:\d{2}(?::\d{2})?)(?:\s*[·•,\-–]\s*(?:Layar|layar)\s*(\d+)[^\]]*)?\]?/#) else { continue }
            let parts = m.1.split(separator: ":").compactMap { Double($0.replacingOccurrences(of: "-", with: "")) }
            let seconds = parts.reduce(0) { $0 * 60 + $1 } * (m.1.hasPrefix("-") ? -1 : 1)
            // Layar disebut di stempel ("[12:34 · Layar 2]") atau di teks; tanpa sebutan = layar 1 (acuan).
            let named = m.2.flatMap { Int($0) }
                ?? bullet.text.firstMatch(of: #/\b[Ll]ayar (\d+)\b/#).flatMap { Int($0.1) }
            let screen = screens.first { $0.screen == named } ?? main
            let shift = screen.offset(base: base)
            guard let frame = screen.frames.min(by: { abs($0.seconds + shift - seconds) < abs($1.seconds + shift - seconds) }) else { continue }
            let text = bullet.text.replacingCharacters(in: m.range, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " —-:"))
            cards.append(card(screen, frame, time: String(m.1), text: text))
        }
        if cards.isEmpty {
            // Tanpa momen dari Claude: maksimal 8 gambar yang tersebar rata, dibagi antar layar.
            let each = max(2, 8 / screens.count)
            for screen in screens {
                let n = min(each, screen.frames.count)
                let step = Double(screen.frames.count - 1) / Double(max(1, n - 1))
                cards += (0..<n).map { screen.frames[Int((Double($0) * step).rounded())] }
                    .map { card(screen, $0, time: MeetingProcessor.signedClock($0.seconds + screen.offset(base: base)), text: "") }
            }
        }
        let videos = all.map { "<a href=\"\($0.videoFile)\">\(many ? escape($0.title) + " (" + $0.videoFile + ")" : "Buka rekaman layar (" + $0.videoFile + ")")</a>" }
            .joined(separator: " · ")
        let total = all.reduce(0) { $0 + $1.frames.count }
        return """
        <p class="note">\(videos) · \(total) gambar kunci\(many ? "" : " di folder \(Meeting.framesDir)/") · klik gambar untuk memutar dari menit itu</p>
        <div class="shots">
        \(cards.joined(separator: "\n"))
        </div>
        """
    }

    /// "Mas Adam & Mbak Ajeng (belum ditegaskan)" → ["Adam", "Ajeng"].
    private static func people(_ pic: String) -> [String] {
        guard pic.lowercased() != "belum disebut" else { return [] }
        let clean = pic.replacing(#/\([^)]*\)/#, with: "")
        var result: [String] = []
        for part in clean.split(whereSeparator: { "&/,".contains($0) }).flatMap({ $0.components(separatedBy: " dan ") }) {
            let name = part.replacing(#/(?i)\b(dibantu|mas|mbak|pak|bu|bang|kak)\b/#, with: "").trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !result.contains(name) { result.append(name.prefix(1).uppercased() + name.dropFirst()) }
        }
        return result
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func inline(_ text: String) -> String {
        escape(text)
            .replacing(#/\*\*(.+?)\*\*/#) { "<strong>\($0.1)</strong>" }
            .replacing(#/\*([^*]+)\*/#) { "<em>\($0.1)</em>" }
            .replacing(#/`([^`]+)`/#) { "<code>\($0.1)</code>" }
    }

    private static let template = #"""
    <!doctype html>
    <html lang="id">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>{{TITLE}}</title>
    <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Bricolage+Grotesque:opsz,wght@12..96,600;12..96,700&family=IBM+Plex+Mono:wght@500&family=Plus+Jakarta+Sans:ital,wght@0,400;0,500;0,600;0,700;1,400&display=swap">
    <style>
    :root {
      --bg: #eef3f1; --surface: #ffffff; --ink: #12312b; --muted: #557069; --line: #cfdcd8;
      --accent: #0b6b5b; --bad: #b3261e; --warn: #8a5a00; --warn-soft: #fbeccb;
      --display: "Bricolage Grotesque", "Avenir Next", system-ui, sans-serif;
      --body: "Plus Jakarta Sans", "Avenir Next", system-ui, sans-serif;
      --mono: "IBM Plex Mono", ui-monospace, Menlo, monospace;
    }
    @media (prefers-color-scheme: dark) { :root {
      --bg: #0f1c19; --surface: #162723; --ink: #e4efec; --muted: #9db5ae; --line: #2c4640;
      --accent: #5ed0b8; --bad: #ff9c92; --warn: #f2c264; --warn-soft: #43351a; color-scheme: dark;
    } }
    * { box-sizing: border-box; }
    html { scroll-behavior: smooth; scroll-padding-top: 72px; }
    @media (prefers-reduced-motion: reduce) { html { scroll-behavior: auto; } }
    body { margin: 0; background: var(--bg); color: var(--ink); font: 400 15px/1.65 var(--body); -webkit-font-smoothing: antialiased; }
    .wrap { max-width: 980px; margin: 0 auto; padding-inline: 16px; }
    h1, h2, h3 { font-family: var(--display); line-height: 1.15; margin: 0; text-wrap: balance; }
    h1 { font-size: clamp(32px, 5.5vw, 50px); font-weight: 700; letter-spacing: -.02em; }
    h2 { font-size: 27px; font-weight: 700; letter-spacing: -.01em; }
    h3 { font-size: 17px; font-weight: 600; }
    p, ul { margin: 0; }
    ul { padding-left: 18px; display: grid; gap: 5px; }
    strong { font-weight: 700; }
    code { font-family: var(--mono); font-size: .9em; }
    header { padding-block: 44px 28px; display: grid; gap: 12px; }
    .eyebrow { font-size: 12px; font-weight: 700; letter-spacing: .09em; text-transform: uppercase; color: var(--accent); }
    .meta { color: var(--muted); font-size: 14px; }
    nav { position: sticky; top: 0; z-index: 5; background: var(--bg); border-bottom: 1px solid var(--line); }
    nav .wrap { display: flex; gap: 22px; overflow-x: auto; scrollbar-width: none; }
    nav a { flex: none; padding-block: 13px; color: var(--muted); font-size: 14px; font-weight: 600; text-decoration: none; }
    nav a:hover { color: var(--ink); }
    a:focus-visible, button:focus-visible, input:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
    main { display: grid; gap: 52px; padding-block: 32px 72px; }
    section { display: grid; gap: 18px; min-width: 0; }
    .lead { font-size: 17px; line-height: 1.7; max-width: 68ch; }
    .text { max-width: 68ch; }
    .note { color: var(--muted); font-size: 13.5px; max-width: 68ch; }
    .stats { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 1px; background: var(--line); border: 1px solid var(--line); border-radius: 10px; overflow: hidden; }
    .stat { padding: 16px 18px; display: grid; gap: 3px; min-width: 0; background: var(--surface); }
    .stat span { font-size: 12.5px; color: var(--muted); }
    .stat b { font: 500 24px/1.2 var(--mono); letter-spacing: -.02em; overflow-wrap: anywhere; }
    .stat.bad b { color: var(--bad); }
    .decisions { list-style: none; padding: 0; display: grid; grid-template-columns: 1fr 1fr; gap: 0 28px; }
    .decisions li { padding: 11px 0; border-top: 1px solid var(--line); min-width: 0; }
    .filters { display: flex; flex-wrap: wrap; gap: 6px; }
    .filters button { font: 600 13px/1 var(--body); color: var(--muted); background: transparent; border: 1px solid var(--line); border-radius: 999px; padding: 8px 12px; cursor: pointer; }
    .filters button[aria-pressed="true"] { background: var(--accent); border-color: var(--accent); color: var(--bg); }
    .progress { color: var(--muted); font: 500 14px var(--mono); }
    .tasks { list-style: none; padding: 0; gap: 0; background: var(--surface); border: 1px solid var(--line); border-radius: 10px; }
    .tasks li { border-top: 1px solid var(--line); }
    .tasks li:first-child { border-top: 0; }
    .tasks li[hidden] { display: none; }
    .tasks label { display: grid; grid-template-columns: 20px 1fr 190px; gap: 4px 12px; padding: 12px 16px; cursor: pointer; align-items: start; }
    .tasks input { width: 17px; height: 17px; margin: 4px 0 0; accent-color: var(--accent); }
    .tasks .what { min-width: 0; font-weight: 500; }
    .tasks .who { min-width: 0; font-size: 13px; color: var(--muted); line-height: 1.45; }
    .tasks .who b { color: var(--ink); font-weight: 600; display: block; }
    .tasks .who .open { color: var(--warn); }
    .tasks input:checked ~ .what { text-decoration: line-through; color: var(--muted); }
    .cols { display: grid; grid-template-columns: 1fr 1fr; gap: 22px 32px; padding-top: 20px; border-top: 2px solid var(--ink); }
    .item { display: grid; gap: 6px; min-width: 0; align-content: start; font-size: 14.5px; }
    .questions { list-style: none; padding: 0; gap: 2px; }
    .questions li { padding: 11px 14px; background: var(--warn-soft); }
    .questions li:first-child { border-radius: 10px 10px 0 0; }
    .questions li:last-child { border-radius: 0 0 10px 10px; }
    .shots { display: grid; grid-template-columns: repeat(auto-fill, minmax(280px, 1fr)); gap: 22px 20px; }
    .shot { margin: 0; display: grid; gap: 8px; min-width: 0; align-content: start; }
    .shot a { display: block; border-radius: 8px; overflow: hidden; border: 1px solid var(--line); background: var(--surface); }
    .shot img { display: block; width: 100%; aspect-ratio: 16 / 10; object-fit: contain; background: #0b1412; }
    .shot a:hover img { opacity: .9; }
    .shot figcaption { font-size: 14.5px; min-width: 0; }
    .shot time { font: 500 13px var(--mono); color: var(--accent); margin-right: 4px; }
    .shot .screen { font-size: 12px; font-weight: 600; color: var(--muted); border: 1px solid var(--line); border-radius: 999px; padding: 1px 8px; margin-right: 2px; white-space: nowrap; }
    .note a { color: var(--accent); font-weight: 600; }
    @media (max-width: 760px) {
      .decisions, .cols { grid-template-columns: 1fr; }
      .tasks label { grid-template-columns: 20px 1fr; }
      .tasks .who { grid-column: 2; }
    }
    </style>
    </head>
    <body>
    <header class="wrap">
    <div class="eyebrow">Rangkuman meeting</div>
    <h1>{{TITLE}}</h1>
    <p class="meta">{{META}}</p>
    </header>
    <nav aria-label="Bagian halaman"><div class="wrap">
    {{NAV}}
    </div></nav>
    <main class="wrap">
    {{BODY}}
    </main>
    <script>
    const KEY = "jepret-" + "{{KEY}}";
    const list = document.getElementById("tasks");
    if (list) {
      const boxes = [...list.querySelectorAll("input")];
      const progress = document.getElementById("progress");
      let done = {};
      try { done = JSON.parse(localStorage.getItem(KEY)) || {}; } catch (e) {}
      const count = () => { progress.textContent = boxes.filter(b => b.checked).length + "/" + boxes.length + " selesai"; };
      boxes.forEach(box => {
        box.checked = !!done[box.dataset.index];
        box.addEventListener("change", () => {
          done[box.dataset.index] = box.checked;
          try { localStorage.setItem(KEY, JSON.stringify(done)); } catch (e) {}
          count();
        });
      });
      count();
      const filters = document.getElementById("filters");
      filters.addEventListener("click", event => {
        const button = event.target.closest("button");
        if (!button) return;
        filters.querySelectorAll("button").forEach(b => b.setAttribute("aria-pressed", b === button));
        const name = button.dataset.name;
        list.querySelectorAll("li").forEach(li => { li.hidden = !!name && !li.dataset.tags.split("|").includes(name); });
      });
    }
    </script>
    </body>
    </html>
    """#
}
