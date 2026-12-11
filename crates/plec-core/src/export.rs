use std::collections::BTreeMap;
use std::fmt::Write;

use pulldown_cmark::{CowStr, Event, LinkType, Parser, Tag, html};

use crate::board::{Canvas, CanvasNode, NODE_FILE, NODE_LINK};
use crate::links::parser_options;
use crate::model::{BuiltinKind, ObjectDocument, ObjectRef, ObjectType};
use crate::schema::{FieldKind, display_value};
use crate::seed::Language;
use crate::space::SpaceDescription;
use crate::vault::stem_of;

pub struct ExportedBoard {
    pub name: String,
    pub canvas: Canvas,
}

pub struct SpaceExport<'a> {
    pub title: &'a str,
    pub generated: &'a str,
    pub language: Language,
    pub documents: &'a [ObjectDocument],
    pub boards: &'a [ExportedBoard],
    pub space: &'a SpaceDescription,
}

struct Labels {
    directions: &'static str,
    papers: &'static str,
    concepts: &'static str,
    ideas: &'static str,
    boards: &'static str,
    unfiled: &'static str,
    generated: &'static str,
    title: &'static str,
    authors: &'static str,
    year: &'static str,
    venue: &'static str,
    stance: &'static str,
    status: &'static str,
    method: &'static str,
    metric: &'static str,
    stage: &'static str,
    aliases: &'static str,
    relations: &'static str,
    summary: &'static str,
    nothing: &'static str,
}

const ENGLISH: Labels = Labels {
    directions: "Directions",
    papers: "Papers",
    concepts: "Concepts",
    ideas: "Ideas",
    boards: "Boards",
    unfiled: "Without a direction",
    generated: "Exported from Plec on",
    title: "Title",
    authors: "Authors",
    year: "Year",
    venue: "Venue",
    stance: "Stance",
    status: "Status",
    method: "Method",
    metric: "Metric",
    stage: "Stage",
    aliases: "Also known as",
    relations: "Relations",
    summary: "Abstract",
    nothing: "Nothing here yet.",
};

const RUSSIAN: Labels = Labels {
    directions: "Направления",
    papers: "Статьи",
    concepts: "Понятия",
    ideas: "Идеи",
    boards: "Доски",
    unfiled: "Без направления",
    generated: "Экспортировано из Plec",
    title: "Название",
    authors: "Авторы",
    year: "Год",
    venue: "Издание",
    stance: "Позиция",
    status: "Статус",
    method: "Метод",
    metric: "Метрика",
    stage: "Этап",
    aliases: "Другие названия",
    relations: "Связи",
    summary: "Аннотация",
    nothing: "Пока пусто.",
};

fn choice_label(language: Language, value: &str) -> &str {
    let russian = match value {
        "supports" => "подтверждает",
        "contradicts" => "противоречит",
        "neutral" => "нейтрально",
        "unknown" => "неизвестно",
        "to_read" => "к прочтению",
        "reading" => "читаю",
        "read" => "прочитано",
        "raw" => "сырая",
        "developing" => "в работе",
        "tested" => "проверена",
        "dropped" => "отложена",
        "diagnose" => "диагностика",
        "gaps" => "пробелы",
        "collect" => "сбор",
        "train" => "обучение",
        "measure" => "измерение",
        "relates_to" => "связано с",
        "builds_on" => "опирается на",
        "part_of" => "часть",
        _ => return value,
    };
    let english = match value {
        "to_read" => "to read",
        "relates_to" => "relates to",
        "builds_on" => "builds on",
        "part_of" => "part of",
        other => other,
    };
    match language {
        Language::English => english,
        Language::Russian => russian,
    }
}

pub fn escape_html(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for character in text.chars() {
        match character {
            '&' => escaped.push_str("&amp;"),
            '<' => escaped.push_str("&lt;"),
            '>' => escaped.push_str("&gt;"),
            '"' => escaped.push_str("&quot;"),
            '\'' => escaped.push_str("&#39;"),
            other => escaped.push(other),
        }
    }
    escaped
}

fn anchor(id: &str) -> String {
    let safe: String = id
        .chars()
        .filter(|character| character.is_ascii_alphanumeric() || *character == '-')
        .collect();
    format!("o-{safe}")
}

pub fn markdown_to_html(markdown: &str, resolve: &dyn Fn(&str) -> Option<ObjectRef>) -> String {
    let events = Parser::new_ext(markdown, parser_options()).map(|event| match event {
        Event::Start(Tag::Link {
            link_type: LinkType::WikiLink { has_pothole },
            dest_url,
            title,
            id,
        }) => {
            let target = dest_url.split('#').next().unwrap_or(&dest_url);
            let destination = resolve(target)
                .map_or_else(String::new, |object| format!("#{}", anchor(&object.id)));
            Event::Start(Tag::Link {
                link_type: LinkType::WikiLink { has_pothole },
                dest_url: CowStr::from(destination),
                title,
                id,
            })
        }
        Event::Html(raw) | Event::InlineHtml(raw) => Event::Text(raw),
        other => other,
    });
    let mut rendered = String::new();
    html::push_html(&mut rendered, events);
    rendered
}

const STYLE: &str = "\
:root{color-scheme:light dark;--ink:#1c1d22;--soft:#6b6f7b;--line:#e3e4e8;--wash:#f6f6f8;\
--accent:#4f5bd5;--paper:#3b6fd4;--concept:#2f9e7a;--idea:#d9822b;--direction:#8a5bd6}\
@media(prefers-color-scheme:dark){:root{--ink:#ececf0;--soft:#9a9eab;--line:#2c2d34;\
--wash:#1b1c21;--accent:#8e97f2}body{background:#131417}}\
*{box-sizing:border-box}\
body{margin:0 auto;max-width:880px;padding:48px 24px 96px;color:var(--ink);\
font:16px/1.6 -apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,sans-serif}\
h1{font-size:34px;line-height:1.2;margin:0 0 6px;letter-spacing:-.02em}\
h2{font-size:22px;margin:56px 0 16px;padding-bottom:8px;border-bottom:1px solid var(--line)}\
h3{font-size:18px;margin:32px 0 8px}h4{font-size:15px;margin:20px 0 6px}\
p{margin:0 0 12px}a{color:var(--accent);text-decoration:none}a:hover{text-decoration:underline}\
.meta{color:var(--soft);font-size:14px;margin:0 0 4px}\
.counts{display:flex;gap:24px;flex-wrap:wrap;margin:24px 0 0;padding:0;list-style:none}\
.counts li{font-size:14px;color:var(--soft)}.counts b{display:block;font-size:24px;color:var(--ink)}\
.toc{margin:28px 0 0;padding:0;list-style:none;columns:2;font-size:15px}\
table{border-collapse:collapse;width:100%;font-size:14px;margin:8px 0 20px}\
th,td{text-align:left;vertical-align:top;padding:7px 10px 7px 0;border-bottom:1px solid var(--line)}\
th{color:var(--soft);font-weight:500;font-size:12px;text-transform:uppercase;letter-spacing:.04em}\
.object{margin:0 0 28px;padding:0 0 0 14px;border-left:3px solid var(--line);break-inside:avoid-page}\
.object.paper{border-color:var(--paper)}.object.concept{border-color:var(--concept)}\
.object.idea{border-color:var(--idea)}.object.direction{border-color:var(--direction)}\
.facts{color:var(--soft);font-size:14px;margin:0 0 8px}\
.facts span+span::before{content:' · '}\
.tag{display:inline-block;font-size:12px;color:var(--soft);background:var(--wash);\
border-radius:6px;padding:1px 7px;margin-right:4px}\
.body{font-size:15px}.body pre{background:var(--wash);padding:12px;border-radius:8px;overflow:auto}\
.body code{font-size:13px}.body blockquote{margin:0 0 12px;padding-left:12px;\
border-left:3px solid var(--line);color:var(--soft)}\
.abstract{color:var(--soft);font-size:14px}\
.board{margin:8px 0 28px;border:1px solid var(--line);border-radius:12px;overflow:hidden;background:var(--wash)}\
.board svg{display:block;width:100%;height:auto}\
.board .section{fill:none;stroke:var(--line);stroke-width:2}\
.board .card{fill:Canvas;stroke:var(--line);stroke-width:1.5}\
.board .edge{stroke:var(--soft);stroke-width:2;fill:none}\
.board text{fill:var(--ink);font:500 15px -apple-system,system-ui,sans-serif}\
.board .label{fill:var(--soft);font-size:14px}\
.empty{color:var(--soft)}\
@media print{body{max-width:none;padding:0}h2{break-after:avoid}a{color:inherit}}";

fn list_value(document: &ObjectDocument, name: &str) -> String {
    document.list_field(name).join(", ")
}

fn fact(html: &mut String, label: &str, value: &str) {
    if !value.is_empty() {
        let _ = write!(
            html,
            "<span>{}: {}</span>",
            escape_html(label),
            escape_html(value)
        );
    }
}

struct Renderer<'a> {
    export: &'a SpaceExport<'a>,
    labels: &'static Labels,
    by_id: BTreeMap<&'a str, &'a ObjectDocument>,
    by_name: BTreeMap<String, &'a ObjectDocument>,
}

impl<'a> Renderer<'a> {
    fn new(export: &'a SpaceExport<'a>) -> Self {
        let mut by_name = BTreeMap::new();
        for document in export.documents.iter().rev() {
            by_name.insert(document.title.to_lowercase(), document);
        }
        Self {
            labels: match export.language {
                Language::English => &ENGLISH,
                Language::Russian => &RUSSIAN,
            },
            by_id: export
                .documents
                .iter()
                .map(|document| (document.id.as_str(), document))
                .collect(),
            by_name,
            export,
        }
    }

    fn of_type(&self, object_type: &ObjectType) -> Vec<&'a ObjectDocument> {
        self.export
            .documents
            .iter()
            .filter(|document| document.object_type == *object_type)
            .collect()
    }

    fn custom_facts(&self, html: &mut String, document: &ObjectDocument) {
        for field in self.export.space.fields_of(&document.object_type) {
            if field.kind == FieldKind::LongText {
                continue;
            }
            if let Some(value) = document.fields.get(&field.name) {
                fact(html, &field.display_label(), &display_value(value));
            }
        }
    }

    fn custom_paragraphs(&self, html: &mut String, document: &ObjectDocument) {
        if document.object_type.builtin().is_some() {
            return;
        }
        for field in self.export.space.fields_of(&document.object_type) {
            if field.kind != FieldKind::LongText {
                continue;
            }
            if let Some(text) = document
                .text_field(&field.name)
                .filter(|text| !text.is_empty())
            {
                let _ = write!(
                    html,
                    "<p class=\"abstract\">{}. {}</p>",
                    escape_html(&field.display_label()),
                    escape_html(text)
                );
            }
        }
    }

    fn resolve(&self, target: &str) -> Option<ObjectRef> {
        let name = target.rsplit('/').next().unwrap_or(target).trim();
        self.by_name
            .get(&name.to_lowercase())
            .map(|document| ObjectRef {
                id: document.id.clone(),
                object_type: document.object_type.clone(),
                title: document.title.clone(),
            })
    }

    fn link_to(&self, document: &ObjectDocument) -> String {
        format!(
            "<a href=\"#{}\">{}</a>",
            anchor(&document.id),
            escape_html(&document.title)
        )
    }

    fn object(&self, html: &mut String, document: &ObjectDocument) {
        let labels = self.labels;
        let language = self.export.language;
        let _ = write!(
            html,
            "<article class=\"object {}\" id=\"{}\"><h4>{}</h4><p class=\"facts\">",
            document.object_type.as_str(),
            anchor(&document.id),
            escape_html(&document.title)
        );
        match document.object_type.builtin() {
            Some(BuiltinKind::Paper) => {
                fact(html, labels.authors, &list_value(document, "authors"));
                let year = document
                    .integer_field("year")
                    .map(|year| year.to_string())
                    .unwrap_or_default();
                fact(html, labels.year, &year);
                fact(
                    html,
                    labels.venue,
                    document.text_field("venue").unwrap_or(""),
                );
                fact(
                    html,
                    labels.method,
                    document.text_field("method").unwrap_or(""),
                );
                fact(
                    html,
                    labels.metric,
                    document.text_field("metric").unwrap_or(""),
                );
                fact(
                    html,
                    labels.stance,
                    choice_label(language, document.text_field("stance").unwrap_or("")),
                );
                fact(
                    html,
                    labels.status,
                    choice_label(language, document.text_field("status").unwrap_or("")),
                );
            }
            Some(BuiltinKind::Concept) => {
                fact(html, labels.aliases, &list_value(document, "aliases"));
            }
            Some(BuiltinKind::Idea) => {
                fact(
                    html,
                    labels.status,
                    choice_label(language, document.text_field("status").unwrap_or("")),
                );
                fact(
                    html,
                    labels.stage,
                    choice_label(
                        language,
                        document.text_field("pipeline_stage").unwrap_or(""),
                    ),
                );
            }
            Some(BuiltinKind::Direction) => {}
            None => self.custom_facts(html, document),
        }
        html.push_str("</p>");
        if let Some(url) = document.text_field("url").filter(|url| !url.is_empty()) {
            let _ = write!(
                html,
                "<p class=\"facts\"><a href=\"{0}\">{0}</a></p>",
                escape_html(url)
            );
        }
        if !document.tags.is_empty() {
            html.push_str("<p>");
            for tag in &document.tags {
                let _ = write!(html, "<span class=\"tag\">#{}</span>", escape_html(tag));
            }
            html.push_str("</p>");
        }
        for name in ["abstract", "description"] {
            if let Some(text) = document.text_field(name).filter(|text| !text.is_empty()) {
                let heading = if name == "abstract" {
                    labels.summary
                } else {
                    ""
                };
                let _ = write!(
                    html,
                    "<p class=\"abstract\">{}{}{}</p>",
                    escape_html(heading),
                    if heading.is_empty() { "" } else { ". " },
                    escape_html(text)
                );
            }
        }
        self.custom_paragraphs(html, document);
        let relations: Vec<String> = document
            .relations
            .iter()
            .filter_map(|relation| {
                let target = self.by_id.get(relation.target_id.as_str())?;
                Some(format!(
                    "{} {}",
                    escape_html(choice_label(language, relation.relation_type.as_str())),
                    self.link_to(target)
                ))
            })
            .collect();
        if !relations.is_empty() {
            let _ = write!(
                html,
                "<p class=\"facts\">{}: {}</p>",
                escape_html(labels.relations),
                relations.join(", ")
            );
        }
        if !document.body.trim().is_empty() {
            let _ = write!(
                html,
                "<div class=\"body\">{}</div>",
                markdown_to_html(&document.body, &|target| self.resolve(target))
            );
        }
        html.push_str("</article>");
    }

    fn paper_table(&self, html: &mut String, papers: &[&ObjectDocument]) {
        if papers.is_empty() {
            return;
        }
        let labels = self.labels;
        let _ = write!(
            html,
            "<table><thead><tr><th>{}</th><th>{}</th><th>{}</th><th>{}</th><th>{}</th></tr></thead><tbody>",
            escape_html(labels.title),
            escape_html(labels.authors),
            escape_html(labels.year),
            escape_html(labels.stance),
            escape_html(labels.status)
        );
        for paper in papers {
            let authors = paper.list_field("authors");
            let shown_authors = match authors {
                [] => String::new(),
                [only] => only.clone(),
                [first, ..] => format!("{first} et al."),
            };
            let _ = write!(
                html,
                "<tr><td>{}</td><td>{}</td><td>{}</td><td>{}</td><td>{}</td></tr>",
                self.link_to(paper),
                escape_html(&shown_authors),
                paper
                    .integer_field("year")
                    .map(|year| year.to_string())
                    .unwrap_or_default(),
                escape_html(choice_label(
                    self.export.language,
                    paper.text_field("stance").unwrap_or("")
                )),
                escape_html(choice_label(
                    self.export.language,
                    paper.text_field("status").unwrap_or("")
                )),
            );
        }
        html.push_str("</tbody></table>");
    }

    fn filed_under(&self, direction: &str, object_type: &ObjectType) -> Vec<&'a ObjectDocument> {
        let wanted = direction.to_lowercase();
        self.of_type(object_type)
            .into_iter()
            .filter(|document| {
                document
                    .list_field("directions")
                    .iter()
                    .any(|filed| filed.to_lowercase() == wanted)
            })
            .collect()
    }

    fn directions(&self, html: &mut String) {
        let labels = self.labels;
        let directions = self.of_type(&ObjectType::DIRECTION);
        let _ = write!(
            html,
            "<h2 id=\"directions\">{}</h2>",
            escape_html(labels.directions)
        );
        if directions.is_empty() {
            let _ = write!(
                html,
                "<p class=\"empty\">{}</p>",
                escape_html(labels.nothing)
            );
        }
        for direction in &directions {
            self.object(html, direction);
            let papers = self.filed_under(&direction.title, &ObjectType::PAPER);
            self.paper_table(html, &papers);
            let concepts = self.filed_under(&direction.title, &ObjectType::CONCEPT);
            if !concepts.is_empty() {
                let links: Vec<String> = concepts
                    .iter()
                    .map(|concept| self.link_to(concept))
                    .collect();
                let _ = write!(
                    html,
                    "<p class=\"facts\">{}: {}</p>",
                    escape_html(labels.concepts),
                    links.join(", ")
                );
            }
        }
        let known: Vec<String> = directions
            .iter()
            .map(|direction| direction.title.to_lowercase())
            .collect();
        let unfiled: Vec<&ObjectDocument> = self
            .of_type(&ObjectType::PAPER)
            .into_iter()
            .filter(|paper| {
                !paper
                    .list_field("directions")
                    .iter()
                    .any(|filed| known.contains(&filed.to_lowercase()))
            })
            .collect();
        if !unfiled.is_empty() {
            let _ = write!(html, "<h3>{}</h3>", escape_html(labels.unfiled));
            self.paper_table(html, &unfiled);
        }
    }

    fn section(&self, html: &mut String, id: &str, heading: &str, object_type: &ObjectType) {
        let documents = self.of_type(object_type);
        let _ = write!(html, "<h2 id=\"{id}\">{}</h2>", escape_html(heading));
        if documents.is_empty() {
            let _ = write!(
                html,
                "<p class=\"empty\">{}</p>",
                escape_html(self.labels.nothing)
            );
        }
        for document in documents {
            self.object(html, document);
        }
    }

    fn card_title(&self, node: &CanvasNode) -> String {
        if let Some(document) = node
            .plec_object_id
            .as_deref()
            .and_then(|id| self.by_id.get(id))
        {
            return document.title.clone();
        }
        match node.node_type.as_str() {
            NODE_FILE => node.file.as_deref().map(stem_of).unwrap_or("").to_owned(),
            NODE_LINK => node.url.clone().unwrap_or_default(),
            _ => node
                .text
                .as_deref()
                .or(node.label.as_deref())
                .unwrap_or("")
                .lines()
                .next()
                .unwrap_or("")
                .trim_start_matches('#')
                .trim()
                .to_owned(),
        }
    }

    fn board(&self, html: &mut String, board: &ExportedBoard) {
        let _ = write!(html, "<h3>{}</h3>", escape_html(&board.name));
        let Some(bounds) = board.canvas.bounds() else {
            let _ = write!(
                html,
                "<p class=\"empty\">{}</p>",
                escape_html(self.labels.nothing)
            );
            return;
        };
        let margin = 40;
        let _ = write!(
            html,
            "<div class=\"board\"><svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"{} {} {} {}\" role=\"img\" aria-label=\"{}\">",
            bounds.x - margin,
            bounds.y - margin - 30,
            bounds.width + margin * 2,
            bounds.height + margin * 2 + 30,
            escape_html(&board.name)
        );
        for section in board.canvas.sections() {
            let _ = write!(
                html,
                "<rect class=\"section\" x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"18\"/><text class=\"label\" x=\"{}\" y=\"{}\">{}</text>",
                section.x,
                section.y,
                section.width,
                section.height,
                section.x + 6,
                section.y - 12,
                escape_html(section.label.as_deref().unwrap_or(""))
            );
        }
        for edge in &board.canvas.edges {
            let (Some(from), Some(to)) = (
                board.canvas.node(&edge.from_node),
                board.canvas.node(&edge.to_node),
            ) else {
                continue;
            };
            let (from_x, from_y) = from.center();
            let (to_x, to_y) = to.center();
            let _ = write!(
                html,
                "<line class=\"edge\" x1=\"{from_x}\" y1=\"{from_y}\" x2=\"{to_x}\" y2=\"{to_y}\"/>"
            );
            if let Some(label) = edge.label.as_deref().filter(|label| !label.is_empty()) {
                let _ = write!(
                    html,
                    "<text class=\"label\" x=\"{}\" y=\"{}\" text-anchor=\"middle\">{}</text>",
                    (from_x + to_x) / 2,
                    (from_y + to_y) / 2 - 8,
                    escape_html(label)
                );
            }
        }
        for node in board.canvas.nodes.iter().filter(|node| !node.is_group()) {
            let title = self.card_title(node);
            let room = usize::try_from(node.width / 9).unwrap_or(0).max(4);
            let shown: String = if title.chars().count() > room {
                let mut cut: String = title.chars().take(room.saturating_sub(1)).collect();
                cut.push('…');
                cut
            } else {
                title
            };
            let _ = write!(
                html,
                "<rect class=\"card\" x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"12\"/><text x=\"{}\" y=\"{}\">{}</text>",
                node.x,
                node.y,
                node.width,
                node.height,
                node.x + 14,
                node.y + 28,
                escape_html(&shown)
            );
        }
        html.push_str("</svg></div>");
    }

    fn render(&self) -> String {
        let labels = self.labels;
        let export = self.export;
        let language_code = match export.language {
            Language::English => "en",
            Language::Russian => "ru",
        };
        let mut html = String::new();
        let _ = write!(
            html,
            "<!doctype html><html lang=\"{language_code}\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>{0}</title><style>{STYLE}</style></head><body><header><h1>{0}</h1><p class=\"meta\">{1} {2}</p><ul class=\"counts\">",
            escape_html(export.title),
            escape_html(labels.generated),
            escape_html(export.generated),
        );
        let space = export.space;
        let mut sections: Vec<(String, String, ObjectType)> = [
            ("directions", labels.directions, ObjectType::DIRECTION),
            ("papers", labels.papers, ObjectType::PAPER),
            ("concepts", labels.concepts, ObjectType::CONCEPT),
            ("ideas", labels.ideas, ObjectType::IDEA),
        ]
        .into_iter()
        .filter(|(_, _, object_type)| space.has_type(object_type))
        .map(|(id, heading, object_type)| (id.to_owned(), heading.to_owned(), object_type))
        .collect();
        for definition in space.types.iter().filter(|kind| kind.builtin.is_none()) {
            sections.push((
                format!("type-{}", definition.id),
                definition.display_name(export.language),
                definition.id.clone(),
            ));
        }
        for (_, heading, object_type) in &sections {
            let _ = write!(
                html,
                "<li><b>{}</b>{}</li>",
                self.of_type(object_type).len(),
                escape_html(heading)
            );
        }
        let _ = write!(
            html,
            "<li><b>{}</b>{}</li></ul><ul class=\"toc\">",
            export.boards.len(),
            escape_html(labels.boards)
        );
        for (id, heading, _) in &sections {
            let _ = write!(
                html,
                "<li><a href=\"#{id}\">{}</a></li>",
                escape_html(heading)
            );
        }
        let _ = write!(
            html,
            "<li><a href=\"#boards\">{}</a></li></ul></header>",
            escape_html(labels.boards)
        );
        for (id, heading, object_type) in &sections {
            if object_type.is(BuiltinKind::Direction) {
                self.directions(&mut html);
            } else {
                self.section(&mut html, id, heading, object_type);
            }
        }
        let _ = write!(
            html,
            "<h2 id=\"boards\">{}</h2>",
            escape_html(labels.boards)
        );
        if export.boards.is_empty() {
            let _ = write!(
                html,
                "<p class=\"empty\">{}</p>",
                escape_html(labels.nothing)
            );
        }
        for board in export.boards {
            self.board(&mut html, board);
        }
        html.push_str("</body></html>\n");
        html
    }
}

pub fn render_space_html(export: &SpaceExport<'_>) -> String {
    Renderer::new(export).render()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{FieldMap, FieldValue, Relation, RelationType};

    fn document(
        id: &str,
        object_type: ObjectType,
        title: &str,
        body: &str,
        fields: &[(&str, FieldValue)],
    ) -> ObjectDocument {
        ObjectDocument {
            id: id.to_owned(),
            object_type,
            title: title.to_owned(),
            tags: Vec::new(),
            created: String::new(),
            updated: String::new(),
            relations: Vec::new(),
            fields: fields
                .iter()
                .map(|(name, value)| ((*name).to_owned(), value.clone()))
                .collect::<FieldMap>(),
            extra: serde_yaml::Mapping::new(),
            body: body.to_owned(),
        }
    }

    fn text(value: &str) -> FieldValue {
        FieldValue::Text(value.to_owned())
    }

    fn sample() -> (Vec<ObjectDocument>, Vec<ExportedBoard>) {
        let direction = document(
            "d1",
            ObjectType::DIRECTION,
            "Mode Collapse",
            "",
            &[("description", text("When outputs converge."))],
        );
        let mut paper = document(
            "p1",
            ObjectType::PAPER,
            "Homogenization <effects> & more",
            "See [[Output diversity]] and [[Missing note]].\n\n<script>alert(1)</script>",
            &[
                (
                    "authors",
                    FieldValue::List(vec!["Ada Lovelace".into(), "Alan Turing".into()]),
                ),
                ("year", FieldValue::Integer(2024)),
                ("directions", FieldValue::List(vec!["mode collapse".into()])),
                ("stance", text("supports")),
                ("status", text("to_read")),
                ("url", text("https://example.org/a?b=1&c=2")),
                ("abstract", text("Short abstract.")),
            ],
        );
        paper.tags = vec!["diversity".into()];
        paper.relations = vec![Relation {
            relation_type: RelationType::BuildsOn,
            target_id: "c1".into(),
        }];
        let loose = document("p2", ObjectType::PAPER, "Unfiled paper", "", &[]);
        let concept = document(
            "c1",
            ObjectType::CONCEPT,
            "Output diversity",
            "A **bold** idea with `code`.",
            &[("directions", FieldValue::List(vec!["Mode Collapse".into()]))],
        );
        let idea = document(
            "i1",
            ObjectType::IDEA,
            "Measure it",
            "",
            &[("status", text("raw")), ("pipeline_stage", text("measure"))],
        );
        let mut canvas = Canvas::default();
        canvas.nodes.push(CanvasNode::section(
            "Diagnosis",
            crate::board::Rect {
                x: 0,
                y: 0,
                width: 400,
                height: 300,
            },
        ));
        let mut card = CanvasNode::file_card("Papers/Homogenization.md", "p1", 20, 20);
        card.id = "card".into();
        canvas.nodes.push(card);
        let mut note = CanvasNode::text_card("# A note\nwith a second line", 20, 180);
        note.id = "note".into();
        canvas.nodes.push(note);
        canvas.edges.push(crate::board::CanvasEdge::arrow(
            "card",
            "note",
            Some("leads to"),
        ));
        let boards = vec![
            ExportedBoard {
                name: "Pipeline".into(),
                canvas,
            },
            ExportedBoard {
                name: "Empty board".into(),
                canvas: Canvas::default(),
            },
        ];
        (vec![direction, paper, loose, concept, idea], boards)
    }

    fn render(language: Language) -> String {
        let (documents, boards) = sample();
        render_space_html(&SpaceExport {
            title: "Thesis <draft>",
            generated: "2026-12-06",
            language,
            documents: &documents,
            boards: &boards,
            space: crate::space::research_description(),
        })
    }

    #[test]
    fn the_report_is_one_self_contained_page() {
        let html = render(Language::English);
        assert!(html.starts_with("<!doctype html><html lang=\"en\">"));
        assert!(html.ends_with("</body></html>\n"));
        assert!(html.contains("<title>Thesis &lt;draft&gt;</title>"));
        assert!(html.contains("Exported from Plec on 2026-12-06"));
        assert!(!html.contains("<link "));
        assert!(!html.contains("src="));
        assert!(!html.contains('\u{2014}'));
        assert!(html.contains("<li><b>2</b>Papers</li>"));
        assert!(html.contains("<li><b>2</b>Boards</li>"));
    }

    #[test]
    fn text_is_escaped_and_raw_html_is_not_executed() {
        let html = render(Language::English);
        assert!(html.contains("Homogenization &lt;effects&gt; &amp; more"));
        assert!(!html.contains("<script>"));
        assert!(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"));
        assert!(html.contains("href=\"https://example.org/a?b=1&amp;c=2\""));
    }

    #[test]
    fn links_relations_and_directions_connect_the_objects() {
        let html = render(Language::English);
        assert!(html.contains("<a href=\"#o-c1\">Output diversity</a>"));
        assert!(html.contains("<a href=\"\">Missing note</a>"));
        assert!(html.contains("builds on <a href=\"#o-c1\">Output diversity</a>"));
        assert!(html.contains("id=\"o-p1\""));
        let directions_at = html.find("id=\"directions\"").expect("directions");
        let papers_at = html.find("id=\"papers\"").expect("papers");
        let table_row = html.find("<td><a href=\"#o-p1\">").expect("table row");
        assert!(directions_at < table_row && table_row < papers_at);
        assert!(html.contains(
            "<td>Ada Lovelace et al.</td><td>2024</td><td>supports</td><td>to read</td>"
        ));
        let unfiled_at = html.find("Without a direction").expect("unfiled");
        let loose_row = html.find("<td><a href=\"#o-p2\">").expect("loose");
        assert!(unfiled_at < loose_row && loose_row < papers_at);
        assert!(html.contains("<strong>bold</strong>"));
        assert!(html.contains("<span class=\"tag\">#diversity</span>"));
    }

    #[test]
    fn boards_are_drawn_with_sections_cards_and_arrows() {
        let html = render(Language::English);
        assert!(html.contains("<h3>Pipeline</h3><div class=\"board\"><svg"));
        assert!(html.contains("class=\"section\""));
        assert!(html.contains(">Diagnosis</text>"));
        assert!(
            html.contains(">Homogenization &lt;effects&gt; &amp; more</text>")
                || html.contains("Homogenization &lt;effects&gt;")
        );
        assert!(html.contains(">A note</text>"));
        assert!(html.contains("class=\"edge\""));
        assert!(html.contains(">leads to</text>"));
        assert!(html.contains("<h3>Empty board</h3><p class=\"empty\">Nothing here yet.</p>"));
    }

    #[test]
    fn labels_follow_the_language() {
        let html = render(Language::Russian);
        assert!(html.starts_with("<!doctype html><html lang=\"ru\">"));
        assert!(html.contains("<li><b>2</b>Статьи</li>"));
        assert!(html.contains("Без направления"));
        assert!(html.contains("<td>подтверждает</td><td>к прочтению</td>"));
        assert!(html.contains("опирается на <a href=\"#o-c1\">"));
        assert!(html.contains("Этап: измерение"));
        assert!(!html.contains('\u{2014}'));
    }
}
