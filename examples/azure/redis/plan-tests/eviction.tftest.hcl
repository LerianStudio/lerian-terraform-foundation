# Plans the cache under mocks. Midaz keeps balances here before PostgreSQL has
# them: it must never evict.

mock_provider "azurerm" {
  mock_data "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/midaz-terraform-rg/providers/Microsoft.Network/virtualNetworks/midaz-vnet/subnets/private-redis-subnet"
    }
  }
  mock_data "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/midaz-terraform-rg/providers/Microsoft.Network/privateDnsZones/midaz.internal"
    }
  }
}

run "no_eviction" {
  command = plan

  variables {
    resource_group_name = "midaz-terraform-rg"
    redis_name          = "midaz-redis-cache"
    dns_zone_name       = "midaz.internal"
  }

  assert {
    condition     = azurerm_redis_cache.example.redis_configuration[0].maxmemory_policy == "noeviction"
    error_message = "maxmemory_policy must be noeviction."
  }

  # Azure cannot undo clustering: a changed default would reshard existing caches.
  assert {
    condition     = azurerm_redis_cache.example.shard_count == 2
    error_message = "The default shard_count must stay 2."
  }
}
