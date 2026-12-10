import os, re, json, time, sqlite3, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor, as_completed

DB_PATH = os.path.join(os.path.dirname(__file__), "../assets/db/advanced_dict.db")
JARGON_SUFFIXES = ("itis", "osis", "ectomy", "otomy", "pathy", "algia", "emia", "uria", "plasia", "trophy", "phobia", "philia", "logy", "scopy", "graphy")
JARGON_PREFIXES = ("hyper", "hypo", "endo", "exo", "intra", "inter", "peri", "poly", "oligo", "dys", "brady", "tachy", "neuro", "cardio", "gastro", "hepato", "nephro", "osteo", "hemato", "immuno", "pseudo", "proto")

def needs_simplifying(defn: str) -> bool:
    tokens = re.findall(r"[a-zA-Z]{9,}", defn.lower())
    for t in tokens:
        if t.endswith(JARGON_SUFFIXES) or t.startswith(JARGON_PREFIXES):
            return True
    return len(tokens) >= 3

def load_wordnet_simple() -> dict:
    mapping = {}
    try:
        import nltk
        nltk.download("wordnet", quiet=True)
        from nltk.corpus import wordnet as wn
        for syn in wn.all_synsets():
            gloss = syn.definition().strip()
            if gloss and len(gloss) < 160 and not needs_simplifying(gloss):
                for lemma in syn.lemma_names():
                    w = lemma.replace("_", " ").lower()
                    if w not in mapping:
                        mapping[w] = gloss[0].upper() + gloss[1:] + "."
    except Exception as e:
        print("WordNet note:", e, flush=True)
    return mapping

def resolve_gemini_model(api_key: str) -> str:
    url = f"https://generativelanguage.googleapis.com/v1beta/models?key={api_key}"
    with urllib.request.urlopen(url, timeout=30) as resp:
        models = json.loads(resp.read().decode("utf-8")).get("models", [])
    valid = [m["name"].replace("models/", "") for m in models if "generateContent" in m.get("supportedGenerationMethods", [])]
    for pref in ("gemini-2.5-flash", "gemini-2.0-flash", "gemini-1.5-flash", "gemini-flash-latest"):
        for v in valid:
            if pref in v and "lite" not in v and "thinking" not in v:
                return v
    return valid[0] if valid else ""

def simplify_batch(idx_batch, api_key, model):
    idx, items = idx_batch
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key={api_key}"
    lines = [f'{i["id"]}|{i["word"]}|{i["definition"]}' for i in items]
    prompt = "Rewrite each dictionary definition into one clear everyday English sentence a 12-year-old understands. Avoid medical/legal/Latin jargon. Return ONLY JSON mapping id string to simplified string.\n\n" + "\n".join(lines)
    payload = json.dumps({"contents": [{"parts": [{"text": prompt}]}], "generationConfig": {"responseMimeType": "application/json", "temperature": 0.2}}).encode("utf-8")
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            return idx, json.loads(data["candidates"][0]["content"]["parts"][0]["text"]), None
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="ignore")[:200]
            if e.code in (400, 401, 403, 404):
                return idx, {}, f"HTTP {e.code}: {err_body}"
            time.sleep(4 * (attempt + 1))
        except Exception as e:
            if attempt == 2:
                return idx, {}, str(e)
            time.sleep(3 * (attempt + 1))
    return idx, {}, "Max retries"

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
    wn_map = load_wordnet_simple()
    print(f"Loaded {len(wn_map)} plain WordNet glosses", flush=True)
    remaining, matched = [], 0
    for item in flagged:
        if item["word"] in wn_map:
            cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (wn_map[item["word"]], item["id"]))
            matched += 1
        elif item["word"].isalpha() and len(item["word"]) <= 18:
            remaining.append(item)
    conn.commit()
    print(f"Matched WordNet: {matched} | Remaining for Gemini: {len(remaining)}", flush=True)
    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    if api_key and remaining:
        model = resolve_gemini_model(api_key)
        print(f"Using Gemini model: {model}", flush=True)
        test_idx, test_res, test_err = simplify_batch((0, remaining[:10]), api_key, model)
        if test_err:
            print(f"Aborting LLM stage due to API error: {test_err}", flush=True)
        else:
            for k, v in test_res.items():
                if isinstance(v, str) and v.strip():
                    cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (v.strip(), int(k)))
            conn.commit()
            batches = [(i, remaining[i:i+100]) for i in range(10, len(remaining), 100)]
            with ThreadPoolExecutor(max_workers=4) as pool:
                futures = [pool.submit(simplify_batch, b, api_key, model) for b in batches]
                done = 0
                for fut in as_completed(futures):
                    _, res, err = fut.result()
                    if err:
                        print(f"Batch warning: {err}", flush=True)
                    for k, v in res.items():
                        if isinstance(v, str) and v.strip():
                            cur.execute("UPDATE definitions SET simple_definition = ? WHERE id = ?", (v.strip(), int(k)))
                    conn.commit()
                    done += 1
                    if done % 10 == 0 or done == len(batches):
                        print(f"Batches completed: {done}/{len(batches)}", flush=True)
    cur.execute("VACUUM;")
    conn.close()
    print("Done!", flush=True)

if __name__ == "__main__":
    main()
