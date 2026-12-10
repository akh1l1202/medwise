import os
import csv
import sqlite3
import time
import re

csv_path = os.path.expandvars(r'%USERPROFILE%\Downloads\A_Z_medicines_dataset_of_India.csv')
if not os.path.exists(csv_path):
    print(f"Error: {csv_path} does not exist!")
    exit(1)

out_db = os.path.join('assets', 'database', 'indian_medicines.db')
temp_db = os.path.join('assets', 'database', 'indian_medicines_temp.db')

if os.path.exists(temp_db):
    os.remove(temp_db)

print(f"Reading A-Z Medicine Dataset from: {csv_path}")
print(f"Target DB: {out_db}")

conn = sqlite3.connect(temp_db)
cur = conn.cursor()

# SQLite optimizations for fast bulk insert
cur.execute('PRAGMA synchronous = OFF')
cur.execute('PRAGMA journal_mode = MEMORY')

# Refined lean schema: Dropped price, manufacturer, type, and common_symptoms
cur.execute('''
    CREATE TABLE medicines (
        id INTEGER PRIMARY KEY,
        brand_name TEXT NOT NULL,
        active_salt TEXT NOT NULL,
        strength TEXT,
        dosage_form TEXT NOT NULL,
        pack_quantity INTEGER NOT NULL
    )
''')

cur.execute('''
    CREATE VIRTUAL TABLE medicines_fts USING fts5(
        brand_name,
        active_salt,
        content='medicines',
        content_rowid='id'
    )
''')

def parse_composition(c1, c2):
    s1 = c1.strip() if c1 else ''
    s2 = c2.strip() if c2 else ''
    if s1 and s2:
        full = f"{s1} + {s2}"
    else:
        full = s1 or s2
    
    # Extract strength from parentheses e.g. "Amoxycillin (500mg)"
    strengths = re.findall(r'\(([^)]+)\)', full)
    strength_str = ' + '.join(strengths) if strengths else ''
    
    # Clean salt name
    salt_str = re.sub(r'\([^)]*\)', '', full).strip()
    salt_str = re.sub(r'\s+', ' ', salt_str).strip(' +')
    
    return salt_str or "Allopathic Formulation", strength_str

def parse_form(name, pack):
    combo = f"{name} {pack}".lower()
    if 'tablet' in combo or 'tab' in combo:
        return 'Tablet'
    elif 'capsule' in combo or 'cap' in combo:
        return 'Capsule'
    elif 'syrup' in combo or 'suspension' in combo or 'syp' in combo or 'liquid' in combo or 'susp' in combo:
        return 'Syrup'
    elif 'injection' in combo or 'inj' in combo or 'vial' in combo:
        return 'Injection'
    elif 'eye drop' in combo or 'ear drop' in combo or 'drops' in combo or 'drop' in combo:
        return 'Drops'
    elif 'cream' in combo or 'gel' in combo or 'ointment' in combo or 'oint' in combo:
        return 'Ointment'
    elif 'inhaler' in combo or 'respule' in combo or 'rotacap' in combo or 'spray' in combo:
        return 'Inhaler'
    return 'Tablet'

def parse_pack_qty(label):
    if not label:
        return 10
    # Match patterns like 'strip of 10 tablets', 'strip of 15', 'bottle of 100 ml', 'pack of 1'
    m = re.search(r'(?:strip|box|pack|bottle|vial|tube|packet)\s+of\s+(\d+)', label, re.IGNORECASE)
    if m:
        return int(m.group(1))
    nums = re.findall(r'\b\d+\b', label)
    if nums:
        return int(nums[0])
    return 10

# Curated high-priority Indian OTC & Household Essentials missing from Rx scrape
CURATED_OTC_MEDICINES = [
    # Livogen range (Iron & Folic Acid)
    ("Livogen Adult Captab", "Ferrous Fumarate + Folic Acid", "152mg + 750mcg", "Tablet", 15),
    ("Livogen Z Captab", "Ferrous Fumarate + Folic Acid + Zinc Sulphate", "152mg + 750mcg + 61.8mg", "Tablet", 15),
    ("Livogen XT Tablet", "Ferrous Ascorbate + Folic Acid", "100mg + 1.5mg", "Tablet", 10),
    ("Livogen Tonic", "Ferric Ammonium Citrate + Folic Acid + Vitamin B12", "32.8mg + 0.5mg + 7.5mcg", "Syrup", 200),
    ("Livogen Kids Drops", "Ferrous Glycine Sulphate + Folic Acid", "10mg + 100mcg", "Drops", 15),
    # Becosules range (B-Complex + C)
    ("Becosules Capsule", "Vitamin B-Complex + Vitamin C", "B-Complex + 150mg Vitamin C", "Capsule", 20),
    ("Becosules Z Capsule", "Vitamin B-Complex + Vitamin C + Zinc", "B-Complex + 50mg + 41.4mg", "Capsule", 20),
    ("Becosules Performance Capsule", "Multivitamin + Minerals + Amino Acids", "Comprehensive Formula", "Capsule", 30),
    ("Becosules Syrup", "Vitamin B-Complex + Vitamin C", "B-Complex + 50mg", "Syrup", 100),
    # Antacids (Digene & Gelusil)
    ("Digene Antacid Gel Orange", "Magnesium Hydroxide + Aluminium Hydroxide + Simethicone", "25mg + 300mg + 25mg", "Syrup", 200),
    ("Digene Antacid Gel Mint", "Magnesium Hydroxide + Aluminium Hydroxide + Simethicone", "25mg + 300mg + 25mg", "Syrup", 200),
    ("Digene Chewable Tablet Orange", "Aluminium Hydroxide + Magnesium Hydroxide + Simethicone", "300mg + 25mg + 25mg", "Tablet", 15),
    ("Digene Chewable Tablet Mint", "Aluminium Hydroxide + Magnesium Hydroxide + Simethicone", "300mg + 25mg + 25mg", "Tablet", 15),
    ("Gelusil MPS Liquid Mint", "Aluminium Hydroxide + Magnesium Hydroxide + Dimethicone", "250mg + 250mg + 50mg", "Syrup", 200),
    ("Gelusil MPS Chewable Tablet", "Aluminium Hydroxide + Magnesium Hydroxide + Dimethicone", "250mg + 250mg + 50mg", "Tablet", 15),
    # B-Complex & Neuropathy
    ("Neurobion Forte Tablet", "Thiamine + Riboflavin + Nicotinamide + Pyridoxine + Cyanocobalamin", "10mg + 10mg + 45mg + 3mg + 15mcg", "Tablet", 30),
    ("Neurobion Plus Tablet", "Mecobalamin + Pyridoxine + Nicotinamide", "1500mcg + 3mg + 100mg", "Tablet", 10),
    # Multivitamins & Minerals
    ("Supradyn Daily Multivitamin Tablet", "Multivitamin + Minerals + Trace Elements", "Comprehensive Formula", "Tablet", 15),
    ("Revital H Daily Health Capsule", "Ginseng + Multivitamins + Minerals", "Comprehensive Herbal Formula", "Capsule", 30),
    ("Revital H Woman Tablet", "Multivitamins + Minerals + Ginseng", "Formulated for Women", "Tablet", 30),
    # Calcium & Vitamin D3
    ("Shelcal 500 Tablet", "Calcium + Vitamin D3 (Cholecalciferol)", "500mg + 250 IU", "Tablet", 15),
    ("Shelcal HD Tablet", "Calcium + Vitamin D3 (Cholecalciferol)", "500mg + 500 IU", "Tablet", 15),
    ("Shelcal XT Tablet", "Calcium + Vitamin D3 + Mecobalamin + Folic Acid", "500mg + 2000 IU + 1500mcg + 1.5mg", "Tablet", 15),
    ("D-Rise 60K Capsule", "Cholecalciferol (Vitamin D3)", "60000 IU", "Capsule", 4),
    ("D-Rise 60K Sachet", "Cholecalciferol (Vitamin D3)", "60000 IU", "Tablet", 1),
    # Vitamin E & Vitamin C
    ("Evion 400 Capsule", "Tocopheryl Acetate (Vitamin E)", "400mg", "Capsule", 10),
    ("Evion 600 Capsule", "Tocopheryl Acetate (Vitamin E)", "600mg", "Capsule", 10),
    ("Limcee 500mg Chewable Tablet", "Ascorbic Acid + Sodium Ascorbate (Vitamin C)", "500mg", "Tablet", 15),
    ("Celin 500 Tablet", "Ascorbic Acid (Vitamin C)", "500mg", "Tablet", 25),
    # Pain Relief Topical
    ("Volini Pain Relief Gel", "Diclofenac Diethylamine + Linseed Oil + Methyl Salicylate + Menthol", "1.16% + 3% + 10% + 5%", "Ointment", 30),
    ("Volini Maxx Spray", "Diclofenac Diethylamine + Methyl Salicylate + Menthol", "2%", "Inhaler", 55),
    ("Moov Pain Relief Ointment", "Wintergreen Oil + Mint + Eucalyptus + Turpentine", "Ayurvedic Formulation", "Ointment", 25),
    # Laxatives & Decongestants
    ("Cremaffin Syrup Mixed Fruit", "Liquid Paraffin + Milk of Magnesia", "3.75ml + 11.25ml", "Syrup", 225),
    ("Dulcoflex 5mg Tablet", "Bisacodyl", "5mg", "Tablet", 10),
    ("Otrivin Oxy Fast Relief Nasal Spray", "Oxymetazoline", "0.05%", "Drops", 10),
    ("Otrivin Adult Nasal Drops", "Xylometazoline", "0.1%", "Drops", 10),
    ("Liv.52 DS Tablet", "Himsra + Kasani Herbal Extract", "Standard DS", "Tablet", 60),
    ("Liv.52 Syrup", "Himsra + Kasani Herbal Extract", "Herbal Formulation", "Syrup", 200),
    ("Septilin Tablet", "Guggulu + Maharasnadi Quath + Manjishtha", "Immunity Formulation", "Tablet", 60),
]

t0 = time.time()
batch = []
count = 0

with open(csv_path, 'r', encoding='utf-8', errors='ignore') as f:
    reader = csv.DictReader(f)
    for row in reader:
        # Filter discontinued medicines
        if row.get('Is_discontinued', '').strip().upper() == 'TRUE':
            continue
        
        name = row.get('name', '').strip()
        if not name:
            continue
        
        c1 = row.get('short_composition1', '')
        c2 = row.get('short_composition2', '')
        salt, strength = parse_composition(c1, c2)
            
        pack = row.get('pack_size_label', '').strip()
        form = parse_form(name, pack)
        pack_qty = parse_pack_qty(pack)
        
        count += 1
        batch.append((count, name, salt, strength, form, pack_qty))
        
        if len(batch) >= 10000:
            cur.executemany('INSERT INTO medicines VALUES (?,?,?,?,?,?)', batch)
            batch = []
            if count % 50000 == 0:
                print(f"Processed {count} medicines...")

if batch:
    cur.executemany('INSERT INTO medicines VALUES (?,?,?,?,?,?)', batch)

# Insert curated OTC household essentials
print(f"Injecting {len(CURATED_OTC_MEDICINES)} curated Indian OTC & household staples (Livogen, Digene, Becosules, etc.)...")
otc_batch = []
for item in CURATED_OTC_MEDICINES:
    count += 1
    otc_batch.append((count, item[0], item[1], item[2], item[3], item[4]))
cur.executemany('INSERT INTO medicines VALUES (?,?,?,?,?,?)', otc_batch)

print(f"Total inserted medicines: {count}. Building indexes...")
cur.execute('CREATE INDEX idx_brand_name ON medicines(brand_name)')
cur.execute('CREATE INDEX idx_active_salt ON medicines(active_salt)')

print("Building FTS5 index...")
cur.execute('''
    INSERT INTO medicines_fts(rowid, brand_name, active_salt)
    SELECT id, brand_name, active_salt FROM medicines
''')

conn.commit()
conn.close()

t1 = time.time()
size_mb = os.path.getsize(temp_db) / (1024 * 1024)
print(f"Finished building refined database in {t1 - t0:.2f} seconds. File size: {size_mb:.2f} MB")

# Replace target DB
if os.path.exists(out_db):
    os.remove(out_db)
os.rename(temp_db, out_db)

print(f"Successfully generated {out_db} with {count} Indian medicines!")
