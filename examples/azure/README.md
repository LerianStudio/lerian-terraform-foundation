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
with a volume on AKS. `deploy-legacy.sh` always applies this stack: run the other
directories by hand.

**Existing cache:** clustering cannot be undone, so keep `shard_count` at the
value the cache was created with (2 if you never set it). The new default `0`
would ask Azure to remove it.

---

