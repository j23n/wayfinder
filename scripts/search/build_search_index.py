#!/usr/bin/env python3
"""
Builds the on-device search index (search.sqlite) from an OSM extract.

Layers produced:
  1. place            — POIs + named features with coordinates, category, address
  2. place_fts        — FTS5 index (trigram tokenizer → typo-tolerant, any language)
  3. embedding        — optional float16 embedding vectors for semantic search
                        (model must match the app's QueryEmbedder!)

Usage:
  pip install osmium sentence-transformers
  python3 build_search_index.py --pbf region.osm.pbf --out search.sqlite --embeddings
"""
import argparse
import json
import sqlite3
import sys

SCHEMA = """
CREATE TABLE place (
  id INTEGER PRIMARY KEY,
  osm_type TEXT NOT NULL,
  osm_id INTEGER NOT NULL,
  name TEXT NOT NULL,
  category TEXT NOT NULL,
  lat REAL NOT NULL,
  lon REAL NOT NULL,
  address TEXT,
  semantic_hints TEXT
);
CREATE VIRTUAL TABLE place_fts USING fts5(
  name, category, address, semantic_hints,
  content='place', content_rowid='id', tokenize='trigram'
);
CREATE TABLE embedding (
  place_id INTEGER PRIMARY KEY REFERENCES place(id),
  dim INTEGER NOT NULL,
  vec BLOB NOT NULL
);
CREATE INDEX idx_place_osm ON place(osm_type, osm_id);
"""

# Categories we index (extend freely; anything with a name is worth keeping).
CATEGORIES = {
    "amenity": "amenity", "shop": "shop", "tourism": "tourism", "leisure": "leisure",
    "historic": "historic", "natural": "natural", "cuisine": "cuisine",
    "public_transport": "transit", "railway": "transit", "aeroway": "aeroway",
    "man_made": "man_made", "place": "place", "highway": "highway",
}

# Tags folded into semantic_hints at index time — the raw material for
# semantic search ("laptop-friendly", "quiet", "wheelchair", ...).
HINT_KEYS = [
    "wheelchair", "internet_access", "outdoor_seating", "takeaway", "delivery",
    "dog", "smoking", "capacity", "charge", "fee", "opening_hours", "diet:*",
]


def extract(pbf_path):
    """Yield (osm_type, osm_id, name, category, lat, lon, address, hints) using pyosmium."""
    import osmium

    for obj in osmium.FileProcessor(pbf_path).with_locations():
        tags = {t.k: t.v for t in obj.tags}
        name = tags.get("name")
        if not name:
            continue
        category = next((CATEGORIES[k] for k in CATEGORIES if k in tags), None)
        if not category:
            continue

        hints = " · ".join(
            f"{k.replace('diet:', '')}-friendly" if k.startswith("diet:") and v in ("yes", "only") else v
            for k, v in tags.items()
            if any(k == hk or k.startswith(hk.rstrip("*")) for hk in HINT_KEYS)
            and k not in ("name",)
        )

        if isinstance(obj, osmium.osm.Node):
            osm_type, lat, lon = "node", obj.location.lat, obj.location.lon
        else:
            osm_type = "way" if hasattr(obj, "nodes") else "relation"
            try:
                c = getattr(obj, "centroid", None)
                if c is None:
                    continue
                lat, lon = c.lat, c.lon
            except Exception:
                continue

        addr = " ".join(
            tags[k] for k in ("addr:housenumber", "addr:street", "addr:city")
            if k in tags
        )
        yield (osm_type, obj.id, name, category, lat, lon, addr or None, hints or None)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pbf", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--embeddings", action="store_true",
                    help="also embed every place (needs sentence-transformers)")
    args = ap.parse_args()

    db = sqlite3.connect(args.out)
    db.executescript(SCHEMA)

    rows = list(extract(args.pbf))
    print(f"extracted {len(rows)} named places")

    db.executemany(
        "INSERT INTO place (osm_type, osm_id, name, category, lat, lon, address, semantic_hints) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        rows,
    )
    # FTS5 external-content table: rebuild the index from place.
    db.execute("INSERT INTO place_fts(place_fts) VALUES('rebuild')")
    db.commit()

    if args.embeddings:
        import numpy as np
        from sentence_transformers import SentenceTransformer

        # IMPORTANT: the app's QueryEmbedder must use the SAME model + dim.
        # See App/Sources/Search/SearchService.swift → TODO(integration).
        model = SentenceTransformer("paraphrase-multilingual-MiniLM-L12-v2")
        texts = [
            f"{name} ({category}). {hints or ''} {address or ''}"
            for (_, _, name, category, _, _, address, hints) in rows
        ]
        vecs = model.encode(texts, show_progress_bar=True, normalize_embeddings=True)
        dim = vecs.shape[1]
        db.executemany(
            "INSERT INTO embedding (place_id, dim, vec) VALUES (?, ?, ?)",
            [
                (i + 1, dim, vec.astype("<f2").tobytes())
                for i, vec in enumerate(vecs)
            ],
        )
        db.commit()
        print(f"embedded {len(vecs)} places, dim={dim}, float16")

    db.execute("VACUUM")
    db.commit()
    print(f"✓ {args.out}")


if __name__ == "__main__":
    sys.exit(main())
