import os, re, json, gzip, time, sqlite3, urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed

DB_PATH = os.path.join(os.path.dirname(__file__), "../assets/db/advanced_dict.db")
SIMPLE_WIKT_URL = "https://kaikki.org/dictionary/Simple%20English/kaikki.org-dictionary-SimpleEnglish.jsonl.gz"

JARGON_SUFFIXES = ("itis", "osis", "ectomy", "otomy", "pathy", "algia", "emia", "uria", "plasia", "trophy", "phobia", "philia", "logy", "scopy", "graphy")
JARGON_PREFIXES = ("hyper", "hypo", "endo", "exo", "intra", "inter", "peri", "poly", "oligo", "dys", "brady", "tachy", "neuro", "cardio", "gastro", "hepato", "nephro", "osteo", "hemato", "immuno", "pseudo", "proto")

def needs_simplifying(defn: str) -> bool:
    tokens = re.findall(r"[a-zA-Z]{9,}", defn.lower())
    for t in tokens:
        if t.endswith(JARGON_SUFFIXES) or t.startswith(JARGON_PREFIXES):
            return True
    return len(tokens) >= 3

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
        print("Simple Wiktionary note:", e)
    return mapping

def simplify_batch(idx_batch, api_key):
    idx, items = idx_batch
    url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key={api_key}"
    lines = [f'{i["id"]}|{i["word"]}|{i["definition"]}' for i in items]
    prompt = "Rewrite each dictionary definition into one clear everyday English sentence a 12-year-old understands. Avoid medical/legal/Latin jargon. Return ONLY JSON mapping id string to simplified string.\n\n" + "\n".join(lines)
    payload = json.dumps({"contents": [{"parts": [{"text": prompt}]}], "generationConfig": {"responseMimeType": "application/json", "temperature": 0.2}}).encode("utf-8")
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            return idx, json.loads(data["candidates"][0]["content"]["parts"][0]["text"])
        except Exception as e:
            if attempt == 2:
                print(f"Batch {idx} skipped: {e}")
            time.sleep(3 * (attempt + 1))
    return idx, {}

def main():
    conn = sqlite3.connect(DB_PATH)
    cur = conn.cursor()
    cols = [r[1] for r in cur.execute("PRAGMA table_info(definitions)").fetchall()]
    if "simple_definition" not in cols:
        cur.execute("ALTER TABLE definitions ADD COLUMN simple_definition TEXT;")
        conn.commit()
    rows = cur.execute("SELECT d.id, w.word_lower, d.definition FROM definitions d JOIN words w ON d.word_id = w.id WHERE d.simple_definition IS NULL").fetchall()
    flagged = [{"id": r[0], "word": r[1], "definition": r[2]} for r in rows if needs_simplifying(r[2])]
    print(f"Total rows: {len(rows)} | Jargon-heavy flagged: {len(flagged)}", flush=True)
    sw = fetch_simple_wiktionary()
    remaining, matched = [], 0
    for item in flagged:
        if item["word"] in sw:
            cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (sw[item["word"]], item["id"]))
            matched += 1
        else:
            remaining.append(item)
    conn.commit()
    print(f"Matched Simple Wiktionary: {matched} | Remaining for Gemini: {len(remaining)}", flush=True)
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if api_key and remaining:
        batches = [(i, remaining[i:i+120]) for i in range(0, len(remaining), 120)]
        with ThreadPoolExecutor(max_workers=4) as pool:
            futures = [pool.submit(simplify_batch, b, api_key) for b in batches]
            done = 0
            for fut in as_completed(futures):
                _, res = fut.result()
                for k, v in res.items():
                    if isinstance(v, str) and v.strip():
                        cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (v.strip(), int(k)))
                conn.commit()
                done += 1
                if done % 5 == 0 or done == len(batches):
                    print(f"Batches completed: {done}/{len(batches)}", flush=True)
    cur.execute("VACUUM;")
    conn.close()
    print("Done!", flush=True)

if __name__ == "__main__":
    main()
