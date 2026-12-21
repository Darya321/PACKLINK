-- PACKLINK catalog database (SQLite).
-- Built from the CSV files in data/ by db/build_db.rb. Do not edit the .sqlite3 file by hand:
-- edit the CSVs, then run `ruby build.rb` (or `ruby db/build_db.rb`).
--
-- Mirrors the «Материалы» screen in Figma (node 1146:3270):
--   materials        → tabs «Все материалы / Крафт-картон / Гофрокартон / …»
--   filter_groups    → accordions «Материал, Категория товара, … Поставщики»
--   filter_options   → values inside each accordion
--   suppliers        → companies (with the open source each fact came from)
--   offers           → product cards (supplier × material, price «от», size range, scores)
--   offer_options    → which filter values each card matches

PRAGMA foreign_keys = ON;

CREATE TABLE materials (
  id          TEXT PRIMARY KEY,
  name        TEXT NOT NULL,
  sort_order  INTEGER NOT NULL,
  description TEXT,
  use         TEXT,                    -- где применяют
  details     TEXT,                    -- свойства и на что смотреть при выборе
  image       TEXT                     -- фото материала по умолчанию (/images/…)
);

CREATE TABLE filter_groups (
  id          TEXT PRIMARY KEY,
  name        TEXT NOT NULL,
  sort_order  INTEGER NOT NULL
);

CREATE TABLE filter_options (
  id          TEXT PRIMARY KEY,
  group_id    TEXT NOT NULL REFERENCES filter_groups(id),
  name        TEXT NOT NULL,
  sort_order  INTEGER NOT NULL,
  description TEXT
);

CREATE TABLE suppliers (
  id            TEXT PRIMARY KEY,
  name          TEXT NOT NULL,
  legal_name    TEXT,
  inn           TEXT,
  city          TEXT,
  region        TEXT,
  website       TEXT,                    -- официальный сайт (обязателен)
  phone         TEXT,                    -- публичный телефон с сайта компании
  email         TEXT,                    -- публичная почта с сайта компании
  address       TEXT,                    -- адрес офиса/производства с сайта компании
  description   TEXT,
  min_order_qty INTEGER,                 -- минимальный тираж, шт (если известен)
  lead_time     TEXT,                    -- срок изготовления, коротко (как опубликовано на сайте)
  source_url    TEXT NOT NULL,           -- откуда взяты данные
  source_type   TEXT NOT NULL CHECK (source_type IN ('official', 'catalog', 'press', 'registry')),
  checked_at    TEXT NOT NULL,           -- дата проверки, YYYY-MM-DD
  logo          TEXT,                    -- файл в public/images/suppliers/ (пусто = в карточке название текстом)
  logo_source   TEXT,                    -- откуда логотип и на каком основании (разрешение, брендбук, сайт компании)
  notes         TEXT
);

-- Product cards. Empty price / sizes / scores = «нет данных», never guessed.
CREATE TABLE offers (
  id             INTEGER PRIMARY KEY,
  supplier_id    TEXT NOT NULL REFERENCES suppliers(id),
  material_id    TEXT NOT NULL REFERENCES materials(id),
  title          TEXT,                   -- название продукта в карточке
  note           TEXT,
  price_from     REAL,
  price_unit     TEXT,                   -- «шт», «м²», «т»
  length_min_mm  INTEGER, length_max_mm INTEGER,
  width_min_mm   INTEGER, width_max_mm  INTEGER,
  height_min_mm  INTEGER, height_max_mm INTEGER,
  score_strength INTEGER CHECK (score_strength BETWEEN 1 AND 5),
  score_print    INTEGER CHECK (score_print BETWEEN 1 AND 5),
  score_cost     INTEGER CHECK (score_cost BETWEEN 1 AND 5),
  image          TEXT,
  price_note     TEXT,                   -- на какой товар и условия относится цена, источник и дата
  UNIQUE (supplier_id, material_id)
);

-- Which filter values a card (supplier × material) matches, with the source fact as a note.
-- Card-level, so a supplier's «Профиль E» does not light up its гофрокартон card.
CREATE TABLE offer_options (
  supplier_id TEXT NOT NULL,
  material_id TEXT NOT NULL,
  option_id   TEXT NOT NULL REFERENCES filter_options(id),
  note        TEXT,
  PRIMARY KEY (supplier_id, material_id, option_id),
  FOREIGN KEY (supplier_id, material_id) REFERENCES offers(supplier_id, material_id)
);

CREATE INDEX idx_offers_material ON offers(material_id);
CREATE INDEX idx_offer_options_option ON offer_options(option_id);
