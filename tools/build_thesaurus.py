import sqlite3, gzip, shutil, nltk

nltk.download('wordnet', quiet=True)
nltk.download('omw-1.4', quiet=True)
from nltk.corpus import wordnet as wn

conn = sqlite3.connect('thesaurus.db')
c = conn.cursor()
c.execute('CREATE TABLE thesaurus (word_lower TEXT PRIMARY KEY, synonyms TEXT, antonyms TEXT)')

syns_map, ants_map = {}, {}
for syn in wn.all_synsets():
    lemmas = syn.lemmas()
    names = [l.name().replace('_', ' ') for l in lemmas]
    for l in lemmas:
        w = l.name().replace('_', ' ').lower()
        s_set = syns_map.setdefault(w, set())
        for n in names:
            if n.lower() != w:
                s_set.add(n)
        for ant in l.antonyms():
            ants_map.setdefault(w, set()).add(ant.name().replace('_', ' '))

rows = [
    (w, ', '.join(sorted(syns_map.get(w, ()))[:18]), ', '.join(sorted(ants_map.get(w, ()))[:12]))
    for w in sorted(set(syns_map.keys()) | set(ants_map.keys()))
    if syns_map.get(w) or ants_map.get(w)
]
c.executemany('INSERT INTO thesaurus VALUES (?, ?, ?)', rows)
conn.commit()
conn.close()

with open('thesaurus.db', 'rb') as f_in, gzip.open('thesaurus.db.gz', 'wb', compresslevel=9) as f_out:
    shutil.copyfileobj(f_in, f_out)
print(f"Built thesaurus.db.gz with {len(rows)} entries")

