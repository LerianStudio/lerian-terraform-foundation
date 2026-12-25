# Plans the example under mocks. The assertions on the instance live in
# scripts/test-cost-tags.py: it is a nested module resource.

mock_provider "google" {
  mock_data "google_dns_managed_zone" {
    defaults = { dns_name = "midaz.internal." }
  }
}

mock_provider "google-beta" {}

variables {
  project_id         = "test-project"
  instance_name      = "midaz-valkey"
  region             = "us-central1"
  vpc_self_link      = "midaz-network"
  subnet_name        = "midaz-network-subnet"
  replica_count      = 0
  shard_count        = 1
  authorization_mode = "AUTH_DISABLED"
}

run "midaz_instance" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
  }

  variables {
    durable_writes = true
  }
}

# An existing instance: the API refuses both settings in one request.
run "durable_writes_unset" {
  command = plan

  providers = {
    google      = google
    google-beta = google-beta
  }
}
