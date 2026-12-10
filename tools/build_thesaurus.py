import sqlite3, gzip, shutil, urllib.request, nltk

nltk.download('wordnet', quiet=True)
nltk.download('omw-1.4', quiet=True)
from nltk.corpus import wordnet as wn

wn_direct, wn_related, ants_map = {}, {}, {}

def clean(name):
    return name.replace('_', ' ').strip()

for syn in wn.all_synsets():
    lemmas = syn.lemmas()
    names = [clean(l.name()) for l in lemmas]
    neighbor_names = set()
    for rel in (syn.similar_tos() + syn.also_sees() + syn.hyponyms()[:8] + syn.hypernyms()[:3]):
        for nl in rel.lemmas():
            neighbor_names.add(clean(nl.name()))
    for l in lemmas:
        w = clean(l.name()).lower()
        d_set = wn_direct.setdefault(w, set())
        r_set = wn_related.setdefault(w, set())
        for n in names:
            if n.lower() != w:
                d_set.add(n)
                wn_direct.setdefault(n.lower(), set()).add(clean(l.name()))
        for nn in neighbor_names:
            if nn.lower() != w:
                r_set.add(nn)
                wn_related.setdefault(nn.lower(), set()).add(clean(l.name()))
        for ant in l.antonyms():
            a = clean(ant.name())
            if a.lower() != w:
                ants_map.setdefault(w, set()).add(a)
                ants_map.setdefault(a.lower(), set()).add(clean(l.name()))

moby_map = {}
moby_urls = [
    "https://raw.githubusercontent.com/words/moby/master/words.txt",
    "https://www.gutenberg.org/files/3202/files/mthesaur.txt",
]
for url in moby_urls:
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "OpenLex-PackBuilder/1.0"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read().decode("utf-8", errors="ignore")
        for line in raw.splitlines():
            parts = [p.strip() for p in line.split(",") if p.strip()]
            if len(parts) < 2:
                continue
            root = parts[0]
            rk = root.lower()
            r_set = moby_map.setdefault(rk, set())
            for item in parts[1:]:
                ik = item.lower()
                if ik != rk and len(item) <= 32:
                    r_set.add(item)
                    if ik in wn_direct or ik in moby_map:
                        moby_map.setdefault(ik, set()).add(root)
        if len(moby_map) > 10000:
            print(f"Loaded {len(moby_map)} roots from Moby Thesaurus II")
            break
    except Exception as e:
        print(f"Skipping {url}: {e}")

all_words = sorted(set(wn_direct) | set(wn_related) | set(moby_map) | set(ants_map))
rows = []
for w in all_words:
    seen = {w}
    ordered_syns = []
    # 1. Core WordNet synonyms (alphabetical)
    for s in sorted(wn_direct.get(w, ()), key=str.lower):
        if s.lower() not in seen:
            seen.add(s.lower())
            ordered_syns.append(s)
    # 2. WordNet semantic neighbors & bidirectional links (e.g. lover <-> paramour)
    for s in sorted(wn_related.get(w, ()), key=str.lower):
        if s.lower() not in seen:
            seen.add(s.lower())
            ordered_syns.append(s)
    # 3. Moby Thesaurus II rich alternatives (prioritizing single/common words first)
    moby_sorted = sorted(moby_map.get(w, ()), key=lambda x: (x.count(" "), len(x), x.lower()))
    for s in moby_sorted:
        if s.lower() not in seen:
            seen.add(s.lower())
            ordered_syns.append(s)
        if len(ordered_syns) >= 40:
            break
    ordered_ants = sorted({a for a in ants_map.get(w, ()) if a.lower() != w}, key=str.lower)[:20]
    if ordered_syns or ordered_ants:
        rows.append((w, ", ".join(ordered_syns[:40]), ", ".join(ordered_ants)))

conn = sqlite3.connect("thesaurus.db")
c = conn.cursor()
c.execute("CREATE TABLE thesaurus (word_lower TEXT PRIMARY KEY, synonyms TEXT, antonyms TEXT)")
c.executemany("INSERT INTO thesaurus VALUES (?, ?, ?)", rows)
conn.commit()
conn.close()

with open("thesaurus.db", "rb") as f_in, gzip.open("thesaurus.db.gz", "wb", compresslevel=9) as f_out:
    shutil.copyfileobj(f_in, f_out)
print(f"Built enriched thesaurus.db.gz with {len(rows)} entries")
