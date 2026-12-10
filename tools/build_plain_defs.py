import os, re, json, gzip, time, sqlite3, urllib.request

DB_PATH = os.path.join(os.path.dirname(__file__), "../assets/db/advanced_dict.db")
SIMPLE_WIKT_URL = "https://kaikki.org/dictionary/Simple%20English/kaikki.org-dictionary-SimpleEnglish.jsonl.gz"

COMMON = {
    "because","through","between","against","without","another","someone","something",
    "nothing","anything","everyone","everything","person","people","animals","country",
    "whether","however","already","usually","general","special","certain","various",
    "several","similar","different","important","possible","together","including",
    "following","according","relating","consisting","pertaining","character","condition",
    "particular","especially","children","stomach","disease","causing","infection",
    "building","language","movement","position","question","business","interest",
    "material","practice","remember","sentence","standard","understand",
}

def needs_simplifying(defn: str) -> bool:
    words = re.findall(r"[a-zA-Z]{8,}", defn.lower())
    return any(w not in COMMON for w in words)

def fetch_simple_wiktionary() -> dict:
    mapping = {}
    try:
        req = urllib.request.urlopen(SIMPLE_WIKT_URL, timeout=60)
        with gzip.GzipFile(fileobj=req) as gz:
            for line in gz:
                obj = json.loads(line)
                w = (obj.get("word") or "").strip().lower()
                if not w or w in mapping:
                    continue
                for s in obj.get("senses", []):
                    glosses = s.get("glosses") or []
                    if glosses and len(glosses[0]) < 180 and not needs_simplifying(glosses[0]):
                        mapping[w] = glosses[0].strip()
                        break
    except Exception as e:
        print("Simple Wiktionary fetch note:", e)
    return mapping

def simplify_batch_gemini(items: list, api_key: str) -> dict:
    url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key={api_key}"
    prompt_lines = [f'{i["id"]}|{i["word"]}|{i["definition"]}' for i in items]
    instruction = (
        "Rewrite each dictionary definition into one clear, everyday English sentence "
        "a 12-year-old understands. Avoid medical, legal, or Latin jargon. "
        "Return ONLY JSON mapping id string to simplified string.\n\n" + "\n".join(prompt_lines)
    )
    payload = json.dumps({
        "contents": [{"parts": [{"text": instruction}]}],
        "generationConfig": {"responseMimeType": "application/json", "temperature": 0.2}
    }).encode("utf-8")
    req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    txt = data["candidates"][0]["content"]["parts"][0]["text"]
    return json.loads(txt)

def main():
    conn = sqlite3.connect(DB_PATH)
    cur = conn.cursor()
    cols = [r[1] for r in cur.execute("PRAGMA table_info(definitions)").fetchall()]
    if "simple_definition" not in cols:
        cur.execute("ALTER TABLE definitions ADD COLUMN simple_definition TEXT;")
        conn.commit()
    rows = cur.execute("""
        SELECT d.id, w.word_lower, d.definition
        FROM definitions d JOIN words w ON d.word_id = w.id
        WHERE d.simple_definition IS NULL
    """).fetchall()
    flagged = [{"id": r[0], "word": r[1], "definition": r[2]} for r in rows if needs_simplifying(r[2])]
    print(f"Total rows: {len(rows)} | Complex flagged: {len(flagged)}")
    sw = fetch_simple_wiktionary()
    print(f"Loaded {len(sw)} Simple English Wiktionary entries")
    remaining, matched = [], 0
    for item in flagged:
        if item["word"] in sw:
            cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (sw[item["word"]], item["id"]))
            matched += 1
        else:
            remaining.append(item)
    conn.commit()
    print(f"Matched from Simple Wiktionary: {matched} | Remaining for LLM: {len(remaining)}")
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if api_key:
        for i in range(0, len(remaining), 40):
            batch = remaining[i:i+40]
            try:
                res = simplify_batch_gemini(batch, api_key)
                for k, v in res.items():
                    if isinstance(v, str) and v.strip():
                        cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (v.strip(), int(k)))
                conn.commit()
                if (i // 40) % 10 == 0:
                    print(f"LLM progress: {min(i+40, len(remaining))}/{len(remaining)}")
                time.sleep(1.5)
            except Exception as e:
                print(f"Batch {i} error: {e}")
                time.sleep(5)
    cur.execute("VACUUM;")
    conn.close()
    print("Done populating simple_definition!")

if __name__ == "__main__":
    main()
