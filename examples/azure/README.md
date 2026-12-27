# 📦 Module: base-resources

base-resources

# 🏗️ `azure-base-resources` Module

This Terraform module provisions the **foundational resources** required...

---

# 📦 Module: network

network

# 📡 `Network` Module

This Terraform module provisions the complete virtual network architecture required...

---

# 📦 Module: dns

dns

# 🧭 `private-dns` Module

This Terraform module provisions a Private DNS Zone in Azure, links it to an existing...

---

# 📦 Module: database

database

# 🐘 `azure-postgresql-flexible-server` Terraform Module

This Terraform module provisions an **Azure PostgreSQL...

---

# 📦 Module: aks

aks

# ☸️ `azure-aks-cluster` Module

This Terraform module provisions an **Azure Kubernetes Service (AKS)** cluster...

---

# 📦 Module: redis

redis

# 🧭 `azure-redis-cache` Module

This Terraform module provisions an **Azure Redis Cache Premium** instance...

**Do not use this stack for Midaz.** Azure Cache for Redis runs Redis 6.0 and
Midaz needs 7.0 or Valkey 7.2; Azure blocks new customers from creating it and
retires it on September 30, 2028. No managed Redis on Azure writes each change to
disk: Azure Managed Redis does so once per second. Keep the chart's Valkey on,
with a volume on AKS and the Midaz chart at 10.0.3 or later: earlier versions evict
keys and keep nothing on disk. A ledger that already runs on another cache does not
move there by itself: see the last item below. `deploy-legacy.sh` always applies this
stack: run the other directories by hand.

**Existing cache:**

- The next apply turns eviction off (`noeviction`), and a full cache then refuses
  writes. Check the memory usage first. Scale a cache that is near its limit in the
  portal or the CLI: Azure typically keeps the data and does not guarantee it. Never
  resize a Basic cache: Azure deletes all its data. Move it to Standard at the same size
  first, then resize. Wait for each step to finish, set `sku`, `family` and `capacity` in
  `midaz.tfvars` to what the cache has now, run `terraform plan -var-file=midaz.tfvars`
  in `redis/`, and stop if the cache `must be replaced`.
- Keep `shard_count` at the count the cache has now. Azure cannot undo clustering,
  so the `0` of the example is for a new cache only.
- Do not just point a running ledger at another Valkey, the chart's included: the new
  one starts empty, and the balances, idempotency keys and fee debts that were only in
  the old one are lost. No guide covers this move yet: contact Lerian support.

---

