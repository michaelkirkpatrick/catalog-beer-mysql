CREATE TABLE `api_keys` (
  `id` varchar(36) NOT NULL,
  `userID` varchar(36) NOT NULL,
  `requestLimit` int NOT NULL DEFAULT '1000',
  `requestBuffer` int NOT NULL DEFAULT '50',
  `billingEnabled` bit(1) NOT NULL DEFAULT b'0',
  `monthlySpendCapCents` int NOT NULL DEFAULT '5000',
  PRIMARY KEY (`id`),
  KEY `fk_userID` (`userID`) USING BTREE,
  CONSTRAINT `api_keys_ibfk_1` FOREIGN KEY (`userID`) REFERENCES `users` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `api_logging` (
  `id` varchar(36) NOT NULL,
  `apiKey` varchar(36) DEFAULT NULL,
  `timestamp` int DEFAULT NULL,
  `ipAddress` varchar(45) DEFAULT NULL,
  `userAgent` varchar(255) DEFAULT NULL,
  `method` varchar(6) DEFAULT NULL,
  `uri` varchar(255) DEFAULT NULL,
  `body` text,
  `response` text,
  `responseCode` int DEFAULT NULL,
  `durationMs` int unsigned DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_method_ts` (`method`,`timestamp`,`responseCode`,`apiKey`,`uri`,`durationMs`),
  KEY `idx_apiKey_ts` (`apiKey`,`timestamp`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `api_usage` (
  `id` varchar(36) NOT NULL,
  `apiKey` varchar(36) NOT NULL,
  `year` smallint NOT NULL,
  `month` tinyint NOT NULL,
  `count` int NOT NULL,
  `lastUpdated` int NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `idx_apiKey_year_month` (`apiKey`,`year`,`month`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- The audit trail: every change to a catalog record (brewer, beer, location)
-- and to every account setting that matters, with the acting user, key, IP
-- and time. Catalog rows carry `snapshot`, the complete row AFTER the change
-- (a revert writes the previous snapshot back; a delete is recoverable from
-- the previous row). Settings rows carry field/oldValue/newValue. Written by
-- the API's Audit::record()/Audit::set(); read by /brewer/{id}/history and
-- friends, /audit and the revert routes. Design: catalog-beer-api
-- `Claude Ideas/audit-log.md`; see migrations/2026-11-01-audit-log.sql.
--
-- NEVER pruned and NEVER cascaded: no foreign key to any entity table, since
-- a cascading history means a malicious delete erases its own evidence. If
-- this table is ever trimmed it is api_logging with more steps. Excluded by
-- name from cron/prune-api-logging.php and anything like it.
--
-- The previous revision of an entity is the previous row with the same
-- (entityType, entityID), which idx_audit_entity answers; there is no priorID.
-- action='delete' rows carry a NULL snapshot. Baseline rows are
-- action='create', source='backfill', changedAt = the row's createdAt.
CREATE TABLE `audit_log` (
  `id` bigint unsigned NOT NULL AUTO_INCREMENT,
  `entityType` enum('brewer','beer','location','user','api_key','privilege') NOT NULL,
  -- bare; no FK, ever
  `entityID` char(36) NOT NULL,
  `action` enum('create','update','delete','revert','set') NOT NULL,
  -- Records: the complete row AFTER the action. NULL for delete.
  `snapshot` json DEFAULT NULL,
  -- Settings: one field per row.
  `field` varchar(64) DEFAULT NULL,
  `oldValue` text DEFAULT NULL,
  `newValue` text DEFAULT NULL,
  -- set when action='revert': the audit_log.id whose snapshot was restored
  `revertOf` bigint unsigned DEFAULT NULL,
  -- users.id; NULL for cron, webhook and backfill rows
  `actorID` char(36) DEFAULT NULL,
  -- api_keys.id, master keys included (the opposite of api_logging)
  `actorKey` char(36) DEFAULT NULL,
  `source` enum('api','admin','webhook','cron','cleanup','backfill') NOT NULL,
  `ipAddress` varchar(45) DEFAULT NULL,
  -- revert reason, cascade label, backfill label
  `note` varchar(255) DEFAULT NULL,
  `changedAt` int NOT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_audit_entity` (`entityType`,`entityID`,`id`),
  KEY `idx_audit_actor` (`actorID`,`id`),
  KEY `idx_audit_time` (`changedAt`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- Stripe overage billing: one row per key per month with billable overage
-- ($1 per 1,000 requests over the free tier, blocks rounded up). Written by
-- catalog-beer-api cron/bill-usage.php; status advanced by the cron
-- (pending -> invoiced) and by Stripe webhooks (invoiced -> paid / failed /
-- written_off). status='pending' rows roll forward until the unbilled total
-- reaches the $5 invoice floor (or the January annual sweep). No foreign
-- keys, matching api_usage/api_logging: rows are billing history and must
-- survive user/key deletion.
CREATE TABLE `billing_charges` (
  `id` varchar(36) NOT NULL,
  `userID` varchar(36) NOT NULL,
  `apiKey` varchar(36) NOT NULL,
  `year` smallint NOT NULL,
  `month` tinyint NOT NULL,
  `totalRequests` int NOT NULL,
  `billableRequests` int NOT NULL,
  `amountCents` int NOT NULL,
  `stripeInvoiceItemID` varchar(255) DEFAULT NULL,
  `stripeInvoiceID` varchar(255) DEFAULT NULL,
  `status` varchar(20) NOT NULL DEFAULT 'pending',
  `noticeSentAt` int DEFAULT NULL,
  `createdAt` int NOT NULL,
  `lastUpdated` int NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `idx_apiKey_year_month` (`apiKey`,`year`,`month`),
  KEY `idx_userID` (`userID`),
  KEY `idx_status` (`status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `beer` (
  `id` varchar(36) NOT NULL,
  `brewerID` varchar(36) NOT NULL,
  `name` varchar(255) NOT NULL,
  `style` varchar(255) NOT NULL,
  `style_id` varchar(64) DEFAULT NULL,
  `parent` varchar(64) DEFAULT NULL,
  `class` varchar(64) DEFAULT NULL,
  `beverage_type` enum('beer','cider','perry','mead') NOT NULL DEFAULT 'beer',
  `style_confidence` varchar(16) DEFAULT NULL,
  `description` text,
  -- NOT NULL, so there is no "unknown ABV". A 0 here is ambiguous by
  -- construction: it is either a genuine non-alcoholic beer or a placeholder
  -- nobody filled in. The API validates 0 <= abv <= 99.9 and tracks the
  -- ambiguity as the beer_abv_zero metric.
  `abv` decimal(4,1) NOT NULL,
  -- Nullable, and the null is load-bearing: NULL means the bitterness was
  -- never recorded, 0 means the beer has no measurable bitterness. Until
  -- migrations/2026-08-04-ibu-zero-to-null.sql these were the same value —
  -- the 2020 import wrote 0 as an unknown sentinel and the API's empty()
  -- guard made a real 0 unwritable. Range is 0 to 1000; see that migration
  -- for why the ceiling is not 200.
  `ibu` int DEFAULT NULL,
  `cbVerified` bit(1) NOT NULL DEFAULT b'0',
  `brewerVerified` bit(1) NOT NULL DEFAULT b'0',
  `lastModified` int NOT NULL,
  -- Creation timestamp, backfilled from lastModified. See
  -- migrations/2026-07-28-created-at.sql for why that backfill is exact for
  -- ~99% of rows and an upper bound for the rest.
  `createdAt` int NOT NULL DEFAULT '0',
  PRIMARY KEY (`id`),
  KEY `fk_brewerID` (`brewerID`) USING BTREE,
  KEY `idx_beverage_type` (`beverage_type`),
  KEY `idx_parent` (`parent`),
  KEY `idx_class` (`class`),
  KEY `fk_beer_style` (`style_id`),
  KEY `idx_beer_createdAt` (`createdAt`),
  KEY `idx_beer_lastModified` (`lastModified`),
  -- Orders GET /beer's A-Z pages: Beer::getBeers() pages the ids through this
  -- index (ORDER BY name, id; the PK rides along) and then fetches the rows.
  -- The FULLTEXT indexes below cannot order rows; without this every list
  -- page filesorted the table. See migrations/2026-12-08-name-sort-index.sql
  KEY `idx_beer_name` (`name`),
  -- Every FULLTEXT index in this schema assumes the server runs
  -- innodb_ft_min_token_size = 1 (the InnoDB default is 3, which leaves 1-2
  -- character words such as "E9" and "90" out of the index). An index takes
  -- the setting it was built under; after changing it, rebuild with OPTIMIZE
  -- TABLE -- see migrations/2026-12-08-fulltext-min-token-1.sql.
  FULLTEXT KEY `ft_beer_search` (`name`,`style`,`description`),
  -- Name-only index: /beer/search ranks name matches above description/style
  -- matches, which needs MATCH(name) on exactly this column set.
  FULLTEXT KEY `ft_beer_name` (`name`),
  CONSTRAINT `beer_ibfk_1` FOREIGN KEY (`brewerID`) REFERENCES `brewer` (`id`) ON DELETE CASCADE,
  CONSTRAINT `fk_beer_class` FOREIGN KEY (`class`) REFERENCES `style_class` (`slug`),
  CONSTRAINT `fk_beer_parent` FOREIGN KEY (`parent`) REFERENCES `style_parent` (`slug`),
  CONSTRAINT `fk_beer_style` FOREIGN KEY (`style_id`) REFERENCES `style` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `brewer` (
  `id` varchar(36) NOT NULL,
  `name` varchar(255) NOT NULL,
  `description` text,
  `shortDescription` varchar(160) DEFAULT NULL,
  `url` varchar(255) DEFAULT NULL,
  `domainName` varchar(255) DEFAULT NULL,
  `cbVerified` bit(1) NOT NULL DEFAULT b'0',
  `brewerVerified` bit(1) NOT NULL DEFAULT b'0',
  -- Operating status, year-only dates and country. status is the flag the
  -- frontend, search and the location gate read; a closure
  -- whose year is unknown is status=closed with closedYear NULL. countryCode
  -- is ISO 3166-1 alpha-2 like location.countryCode.
  -- See migrations/2026-10-05-brewer-status-country.sql
  `status` enum('active','closed') NOT NULL DEFAULT 'active',
  `foundedYear` smallint unsigned DEFAULT NULL,
  `closedYear` smallint unsigned DEFAULT NULL,
  `countryCode` char(2) NOT NULL DEFAULT 'US',
  `lastModified` int NOT NULL,
  -- See migrations/2026-07-28-created-at.sql
  `createdAt` int NOT NULL DEFAULT '0',
  PRIMARY KEY (`id`),
  UNIQUE KEY `unique_url` (`url`) USING BTREE,
  -- Not unique: brewers may share a domain (one brewer per homepage, any
  -- number of sub-pages -- an acquired brand on its owner's site). The rule
  -- is enforced by the API's BrewerUrl::conflict(). Staff permissions come
  -- from an email-domain match, so a shared domain shares staff by design.
  -- See migrations/2026-09-24-brewer-shared-domain.sql
  KEY `idx_brewer_domain` (`domainName`),
  KEY `idx_brewer_createdAt` (`createdAt`),
  KEY `idx_brewer_status` (`status`),
  KEY `idx_brewer_lastModified` (`lastModified`),
  -- Orders GET /brewer's A-Z pages, as idx_beer_name does for beer.
  -- See migrations/2026-12-08-name-sort-index.sql
  KEY `idx_brewer_name` (`name`),
  FULLTEXT KEY `ft_brewer_search` (`name`,`description`,`shortDescription`),
  -- Name-only index: /brewer/search ranks name matches above description
  -- matches, which needs MATCH(name) on exactly this column set.
  FULLTEXT KEY `ft_brewer_name` (`name`),
  CONSTRAINT `chk_brewer_closed_year` CHECK (`closedYear` IS NULL OR `status` = 'closed'),
  CONSTRAINT `chk_brewer_years` CHECK (`foundedYear` IS NULL OR `closedYear` IS NULL OR `closedYear` >= `foundedYear`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `error_log` (
  `id` varchar(36) NOT NULL,
  `errorNumber` varchar(255) DEFAULT NULL,
  `errorMessage` text,
  `badData` blob,
  `userID` varchar(36) DEFAULT NULL,
  `URI` varchar(255) DEFAULT NULL,
  `ipAddress` varchar(45) DEFAULT NULL,
  `timestamp` int DEFAULT NULL,
  `filename` varchar(255) DEFAULT NULL,
  `resolved` bit(1) DEFAULT b'0',
  PRIMARY KEY (`id`),
  KEY `fk_userID` (`userID`) USING BTREE,
  KEY `idx_resolved_timestamp` (`resolved`,`timestamp`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `location` (
  `id` varchar(36) NOT NULL,
  `brewerID` varchar(36) NOT NULL,
  `name` varchar(255) DEFAULT NULL,
  `url` varchar(255) DEFAULT NULL,
  `countryCode` varchar(2) NOT NULL,
  -- The address, nullable as a block: NULL line1 means no address on file.
  -- One vocabulary for every country (Google's postalAddress); the US rules
  -- and the telephone shape are CHECKs below. See
  -- migrations/2026-10-13-international-addresses.sql and
  -- migrations/2026-10-17-location-address-merge.sql
  `line1` varchar(255) DEFAULT NULL,
  `line2` varchar(255) DEFAULT NULL,
  `locality` varchar(255) DEFAULT NULL,
  `dependentLocality` varchar(255) DEFAULT NULL,
  `sub_code` varchar(6) DEFAULT NULL,
  `postalCode` varchar(20) DEFAULT NULL,
  `formatted` json DEFAULT NULL,
  `languageCode` varchar(8) DEFAULT NULL,
  `telephone` varchar(16) DEFAULT NULL,
  `validatedAt` int DEFAULT NULL,
  `latitude` float(9,7) DEFAULT NULL,
  `longitude` float(10,7) DEFAULT NULL,
  `cbVerified` bit(1) NOT NULL DEFAULT b'0',
  `brewerVerified` bit(1) NOT NULL DEFAULT b'0',
  `lastModified` int NOT NULL,
  -- See migrations/2026-07-28-created-at.sql
  `createdAt` int NOT NULL DEFAULT '0',
  PRIMARY KEY (`id`),
  KEY `fk_brewerID` (`brewerID`),
  KEY `idx_location_createdAt` (`createdAt`),
  KEY `idx_location_lastModified` (`lastModified`),
  KEY `idx_location_country_sub` (`countryCode`,`sub_code`),
  KEY `idx_location_postal` (`countryCode`,`postalCode`),
  CONSTRAINT `fk_brewerID` FOREIGN KEY (`brewerID`) REFERENCES `brewer` (`id`) ON DELETE CASCADE,
  CONSTRAINT `fk_location_sub_code` FOREIGN KEY (`sub_code`) REFERENCES `subdivisions` (`sub_code`),
  CONSTRAINT `chk_location_address` CHECK ((`line1` IS NULL) = (`locality` IS NULL)),
  CONSTRAINT `chk_location_us_sub` CHECK (`line1` IS NULL OR `countryCode` <> 'US' OR `sub_code` IS NOT NULL),
  CONSTRAINT `chk_location_us_postal` CHECK (`line1` IS NULL OR `countryCode` <> 'US' OR `postalCode` REGEXP '^[0-9]{5}(-[0-9]{4})?$'),
  CONSTRAINT `chk_location_tel` CHECK (`telephone` IS NULL OR `telephone` REGEXP '^\\+[1-9][0-9]{6,14}$')
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `metrics_daily` (
  `snapshotDate` date NOT NULL,
  `metric` varchar(64) NOT NULL,
  `dimension` varchar(64) NOT NULL DEFAULT '',
  `value` bigint NOT NULL,
  PRIMARY KEY (`snapshotDate`,`metric`,`dimension`),
  KEY `idx_metric_date` (`metric`,`snapshotDate`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `post` (
  `id` varchar(36) NOT NULL,
  -- news: announcements at /news. api: one row per catalog-beer-api release,
  -- the only channel with a version or a breaking flag.
  `channel` enum('news','api') NOT NULL,
  `slug` varchar(120) NOT NULL,
  `title` varchar(200) NOT NULL,
  `summary` varchar(500) DEFAULT NULL,
  -- Admin-authored Markdown (raw HTML allowed), rendered by the frontend;
  -- only admin keys may write a post.
  `body` mediumtext NOT NULL,
  `version` varchar(20) DEFAULT NULL,
  `breaking` bit(1) NOT NULL DEFAULT b'0',
  `status` enum('draft','published') NOT NULL DEFAULT 'draft',
  -- The date readers see; separate from createdAt so imports can back-date.
  `publishedAt` int DEFAULT NULL,
  `createdAt` int NOT NULL,
  `lastModified` int NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_post_slug` (`channel`,`slug`),
  UNIQUE KEY `uq_post_version` (`channel`,`version`),
  KEY `idx_post_feed` (`channel`,`status`,`publishedAt`),
  CONSTRAINT `chk_post_version` CHECK (`version` IS NULL OR `channel` = 'api'),
  CONSTRAINT `chk_post_breaking` CHECK (`breaking` = b'0' OR `channel` = 'api'),
  CONSTRAINT `chk_post_published` CHECK (`status` = 'draft' OR `publishedAt` IS NOT NULL)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `privileges` (
  `id` varchar(36) NOT NULL,
  `userID` varchar(36) NOT NULL,
  `brewerID` varchar(36) NOT NULL,
  PRIMARY KEY (`id`),
  KEY `fk_userID` (`userID`) USING BTREE,
  KEY `fk_brewerID` (`brewerID`) USING BTREE,
  CONSTRAINT `privileges_ibfk_1` FOREIGN KEY (`userID`) REFERENCES `users` (`id`) ON DELETE CASCADE,
  CONSTRAINT `privileges_ibfk_2` FOREIGN KEY (`brewerID`) REFERENCES `brewer` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `subdivisions` (
  -- ISO 3166-2: country, hyphen, up to three characters (US-CA, GB-ENG).
  -- Seeded for the 40 Google Address Validation regions at the level Google
  -- reports as an administrative area; names in the local official form.
  -- See migrations/2026-10-13-international-addresses.sql
  `sub_code` varchar(6) NOT NULL,
  `countryCode` char(2) NOT NULL DEFAULT 'US',
  `sub_name` varchar(255) NOT NULL,
  `sub_type` varchar(32) DEFAULT NULL,
  `parentCode` varchar(6) DEFAULT NULL,
  PRIMARY KEY (`sub_code`),
  KEY `idx_sub_country` (`countryCode`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `users` (
  `id` varchar(36) NOT NULL,
  `email` varchar(255) NOT NULL,
  `passwordHash` varchar(255) NOT NULL,
  `name` varchar(255) NOT NULL,
  `emailVerified` bit(1) NOT NULL DEFAULT b'0',
  `emailAuth` varchar(36) DEFAULT NULL,
  `emailAuthSent` int DEFAULT NULL,
  -- A requested change of email, held until the new inbox confirms it (API
  -- 6.10.0). NULL as a block when none is pending. The code is separate from
  -- emailAuth, which belongs to sign-up verification.
  -- See migrations/2026-11-06-users-pending-email.sql
  `pendingEmail` varchar(255) DEFAULT NULL,
  `pendingEmailAuth` varchar(36) DEFAULT NULL,
  `pendingEmailSent` int DEFAULT NULL,
  `passwordResetSent` int DEFAULT NULL,
  `passwordResetKey` varchar(36) DEFAULT NULL,
  -- +1 each time the password is set. The website stores it in every session
  -- and ends one whose number is behind: a new password signs out everywhere
  -- else. See migrations/2026-11-13-users-session-gen.sql
  `sessionGen` int NOT NULL DEFAULT 0,
  `admin` bit(1) NOT NULL DEFAULT b'0',
  `stripeCustomerID` varchar(255) DEFAULT NULL,
  -- Mirror of the jurisdiction parts of the billing address Stripe holds (API
  -- 6.14.0), for sales tax: country, state and postal code only. NULL as a
  -- block when none is on file.
  -- See migrations/2026-12-29-users-billing-address.sql
  `billingCountry` char(2) DEFAULT NULL,
  `billingState` varchar(64) DEFAULT NULL,
  `billingPostalCode` varchar(20) DEFAULT NULL,
  `billingAddressAt` int DEFAULT NULL,
  `createdAt` int DEFAULT NULL,
  `signupIP` varchar(45) DEFAULT NULL,
  `signupNet` varchar(45) DEFAULT NULL,
  PRIMARY KEY (`id`),
  UNIQUE KEY `unique_email` (`email`) USING BTREE,
  UNIQUE KEY `unique_passwordResetKey` (`passwordResetKey`) USING BTREE,
  UNIQUE KEY `unique_pendingEmailAuth` (`pendingEmailAuth`),
  KEY `idx_users_createdAt` (`createdAt`),
  KEY `idx_users_signupNet_createdAt` (`signupNet`,`createdAt`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style_class` (
  `slug` varchar(64) NOT NULL,
  `name` varchar(255) NOT NULL,
  `beverage_type` enum('beer','cider','perry','mead') NOT NULL DEFAULT 'beer',
  `sort_order` int DEFAULT NULL,
  PRIMARY KEY (`slug`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style_parent` (
  `slug` varchar(64) NOT NULL,
  `name` varchar(255) NOT NULL,
  `beverage_type` enum('beer','cider','perry','mead') NOT NULL DEFAULT 'beer',
  `class` varchar(64) DEFAULT NULL,
  `description` text,
  `sort_order` int DEFAULT NULL,
  PRIMARY KEY (`slug`),
  KEY `idx_beverage_type` (`beverage_type`),
  KEY `idx_class` (`class`),
  CONSTRAINT `fk_parent_class` FOREIGN KEY (`class`) REFERENCES `style_class` (`slug`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style` (
  `id` varchar(64) NOT NULL,
  `canonical_name` varchar(255) NOT NULL,
  -- canonical_name + every style_alias row, as one FULLTEXT document. Lets
  -- GET /style/search score identity terms against a single corpus, and is the
  -- only reason "IPA" can reach styles whose names spell out "India Pale Ale".
  -- Denormalized: rebuild with migrations/rebuild-style-search-name.sql after
  -- every vocabulary reseed, or search silently goes stale.
  `search_name` text,
  `beverage_type` enum('beer','cider','perry','mead') NOT NULL DEFAULT 'beer',
  `parent` varchar(64) NOT NULL,
  `source` varchar(32) NOT NULL,
  `is_catch_all` tinyint(1) NOT NULL DEFAULT '0',
  -- Cataloged beers using this style. A ranking tiebreaker for
  -- GET /style/search, so styles no beer uses stop outranking styles thousands
  -- of beers use. Denormalized and stale by design; refresh with
  -- migrations/refresh-style-beer-count.sql on the sitemap cron's cadence.
  `beer_count` int NOT NULL DEFAULT '0',
  `abv_min` decimal(4,1) DEFAULT NULL,
  `abv_max` decimal(4,1) DEFAULT NULL,
  `ibu_min` int DEFAULT NULL,
  `ibu_max` int DEFAULT NULL,
  `srm_min` decimal(4,1) DEFAULT NULL,
  `srm_max` decimal(4,1) DEFAULT NULL,
  `og_min` decimal(5,3) DEFAULT NULL,
  `og_max` decimal(5,3) DEFAULT NULL,
  `fg_min` decimal(5,3) DEFAULT NULL,
  `fg_max` decimal(5,3) DEFAULT NULL,
  PRIMARY KEY (`id`),
  KEY `idx_beverage_type` (`beverage_type`),
  KEY `idx_parent` (`parent`),
  FULLTEXT KEY `ft_style_search_name` (`search_name`),
  CONSTRAINT `fk_style_parent` FOREIGN KEY (`parent`) REFERENCES `style_parent` (`slug`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style_alias` (
  `alias` varchar(255) NOT NULL,
  `style_id` varchar(64) NOT NULL,
  PRIMARY KEY (`alias`),
  KEY `fk_style_alias_style` (`style_id`),
  CONSTRAINT `fk_style_alias_style` FOREIGN KEY (`style_id`) REFERENCES `style` (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style_content` (
  `style_id` varchar(64) NOT NULL,
  `description` text NOT NULL,
  `appearance` text DEFAULT NULL,
  `aroma` text DEFAULT NULL,
  `flavor` text DEFAULT NULL,
  `mouthfeel` text DEFAULT NULL,
  `history` text NOT NULL,
  `notes` text DEFAULT NULL,
  `commercial_examples` json DEFAULT NULL,
  `sources` json DEFAULT NULL,
  PRIMARY KEY (`style_id`),
  FULLTEXT KEY `ft_style_content_search` (`description`),
  CONSTRAINT `fk_style_content_style` FOREIGN KEY (`style_id`) REFERENCES `style` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `parent_alias` (
  `alias` varchar(255) NOT NULL,
  `parent` varchar(64) NOT NULL,
  PRIMARY KEY (`alias`),
  KEY `fk_parent_alias_parent` (`parent`),
  CONSTRAINT `fk_parent_alias_parent` FOREIGN KEY (`parent`) REFERENCES `style_parent` (`slug`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `class_alias` (
  `alias` varchar(255) NOT NULL,
  `class` varchar(64) NOT NULL,
  PRIMARY KEY (`alias`),
  KEY `fk_class_alias_class` (`class`),
  CONSTRAINT `fk_class_alias_class` FOREIGN KEY (`class`) REFERENCES `style_class` (`slug`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE `style_meta` (
  `id` tinyint NOT NULL DEFAULT '1',
  `version` varchar(32) NOT NULL,
  `last_updated` varchar(32) NOT NULL,
  `seeded_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  CONSTRAINT `chk_style_meta_single` CHECK ((`id` = 1))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
