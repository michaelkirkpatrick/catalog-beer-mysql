-- 2026-12-29 — users.billingCountry / billingState / billingPostalCode /
-- billingAddressAt: where a paying customer's billing address is.
--
-- Why: from January 1, 2027 California taxes prewritten software accessed
-- remotely (SB 122), and the place of a sale is "the purchaser's known address
-- in this state shown in the seller's records" (Rev. & Tax. Code § 6010.5(b)(3)),
-- billing address first. A sale with no California address on file is deemed
-- outside the state, but only for a seller who "made a reasonable effort to
-- obtain accurate and complete address information" (§ 6054). Until now nothing
-- asked for an address at all.
--
-- Stripe holds the full address (Checkout requires it from API 6.14.0 and the
-- webhook copies it onto the Stripe customer). These columns are a mirror of
-- the three parts that say which jurisdiction a customer is in, so revenue can
-- be counted by state without calling Stripe. The street and city stay in
-- Stripe. NULL as a block for an account with no address on file.
--
--   billingCountry     ISO 3166-1 alpha-2, as Stripe returns it
--   billingState       Stripe's `state`: the two-letter code for US addresses,
--                      free text elsewhere; NULL when the source is a card
--                      that carried only a postal code
--   billingPostalCode  as entered
--   billingAddressAt   when the mirror last changed
--
-- Run BEFORE deploying the API that names the columns (Billing::status()
-- selects them on every GET /billing). Safe to run early: nothing reads them
-- until that deploy.

ALTER TABLE users
  ADD COLUMN billingCountry char(2) DEFAULT NULL AFTER stripeCustomerID,
  ADD COLUMN billingState varchar(64) DEFAULT NULL AFTER billingCountry,
  ADD COLUMN billingPostalCode varchar(20) DEFAULT NULL AFTER billingState,
  ADD COLUMN billingAddressAt int DEFAULT NULL AFTER billingPostalCode;
