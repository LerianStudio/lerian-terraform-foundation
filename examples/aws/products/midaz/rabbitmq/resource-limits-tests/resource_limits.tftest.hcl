# Mocked-provider tests for the rabbitmq-amazonmq module behaviour reached
# through this root: the RabbitMQ 4.x precondition, the aws_mq_configuration that
# carries resource_limits, and the amqps:// endpoint selection.
#
# Eleven runs point `module` at _modules/rabbitmq-amazonmq directly. Resources
# of a nested module are not addressable from a root's assertions and
# expect_failures only accepts objects of the module under test, so running the
# module itself is the only way to assert on aws_mq_configuration.main and
# aws_mq_broker.main. The three root_* runs at the end plan this root, to check
# what it passes to the module.
#
# This suite lives in resource-limits-tests/, not the default tests/, so the
# root keeps its Terraform 1.5 floor: mock_provider needs 1.7 and `validate`
# parses the default test directory. Run it with -test-directory (also on init).

mock_provider "aws" {
  mock_data "aws_vpc" {
    defaults = { id = "vpc-12345678", cidr_block = "10.0.0.0/16" }
  }
  mock_data "aws_subnets" {
    defaults = { ids = ["subnet-12345678", "subnet-87654321"] }
  }
  mock_data "aws_subnet" {
    defaults = { availability_zone = "us-east-1a" }
  }
  # The shared broker as AmazonMQ reports it. The https entry comes first on
  # purpose: it is the Prometheus endpoint of 4.2+, listed before amqps://.
  mock_data "aws_mq_broker" {
    defaults = {
      id              = "b-shared1234"
      deployment_mode = "SINGLE_INSTANCE"
      instances = [{
        console_url = "https://b-shared1234.mq.us-east-1.on.aws"
        ip_address  = "10.0.0.11"
        endpoints = [
          "https://b-shared1234.mq.us-east-1.on.aws:16001",
          "amqps://b-shared1234.mq.us-east-1.on.aws:5671",
        ]
      }]
    }
  }
  # latest_revision is set here and not on the broker's configuration block, so
  # the broker's revision only matches it when the module passes it through.
  mock_resource "aws_mq_configuration" {
    defaults = { latest_revision = 7 }
  }
  # The broker this module creates, with the same endpoint order.
  mock_resource "aws_mq_broker" {
    defaults = {
      instances = [{
        console_url = "https://b-1234abcd.mq.us-east-1.on.aws"
        ip_address  = "10.0.0.10"
        endpoints = [
          "https://b-1234abcd.mq.us-east-1.on.aws:16001",
          "amqps://b-1234abcd.mq.us-east-1.on.aws:5671",
        ]
      }]
    }
  }
}

# aws_mq_broker validates the password length, and a mocked string is shorter.
mock_provider "random" {
  mock_resource "random_password" {
    defaults = { result = "Mock-Password_0123456789.abcdefgh~X" }
  }
}

variables {
  product                = "midaz"
  environment            = "dev"
  broker_deployment_mode = "SINGLE_INSTANCE"
}

# 4.x does not run on mq.m5.*: caught at plan time, not by CreateBroker.
run "v4x_on_m5_fails_precondition" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.3"
    host_instance_type = "mq.m5.large"
  }

  expect_failures = [aws_mq_broker.main]
}

# A broker still on 3.13 gets no configuration: AWS rejects 4.x content there.
run "v3_13_on_m5_creates_no_configuration" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "3.13"
    host_instance_type = "mq.m5.large"
  }

  assert {
    condition     = length(aws_mq_configuration.main) == 0
    error_message = "3.13 must not create an aws_mq_configuration."
  }

  assert {
    condition     = length(aws_mq_broker.main) == 1 && length(aws_mq_broker.main[0].configuration) == 0
    error_message = "3.13 broker must not reference a configuration."
  }
}

# Default resource_limits on 4.3: one configuration, referenced by the broker.
run "v4_3_default_limits_create_configuration" {
  command = apply

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.3"
    host_instance_type = "mq.m7g.medium"
  }

  assert {
    condition     = length(aws_mq_configuration.main) == 1
    error_message = "4.3 with the default resource_limits must create one aws_mq_configuration."
  }

  assert {
    condition     = strcontains(aws_mq_configuration.main[0].data, "max_message_size = 134217728")
    error_message = "The configuration must carry max_message_size = 134217728."
  }

  assert {
    condition     = aws_mq_configuration.main[0].engine_type == "RabbitMQ" && aws_mq_configuration.main[0].engine_version == "4.3"
    error_message = "The configuration must target RabbitMQ 4.3."
  }

  assert {
    condition     = length(aws_mq_broker.main[0].configuration) == 1 && aws_mq_broker.main[0].configuration[0].id == aws_mq_configuration.main[0].id && aws_mq_broker.main[0].configuration[0].revision == aws_mq_configuration.main[0].latest_revision
    error_message = "The broker must reference the configuration at its latest revision."
  }

  assert {
    condition     = output.configuration_id == aws_mq_configuration.main[0].id
    error_message = "configuration_id must expose the configuration."
  }

  # amqp_endpoint picks the amqps:// entry although the https one is listed first.
  assert {
    condition     = output.endpoint == "b-1234abcd.mq.us-east-1.on.aws" && output.port == 5671
    error_message = "endpoint/port must come from the amqps:// entry, not the https Prometheus endpoint."
  }
}

# Several keys render one sorted "key = value" line each.
run "several_limits_render_sorted" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.3"
    host_instance_type = "mq.m7g.medium"
    resource_limits = {
      vhost_max        = 10
      connection_max   = 100
      max_message_size = 1048576
    }
  }

  assert {
    condition     = aws_mq_configuration.main[0].data == "connection_max = 100\nmax_message_size = 1048576\nvhost_max = 10\n"
    error_message = "The data must hold one sorted key = value line per limit."
  }
}

run "empty_limits_create_no_configuration" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.3"
    host_instance_type = "mq.m7g.medium"
    resource_limits    = {}
  }

  assert {
    condition     = length(aws_mq_configuration.main) == 0
    error_message = "An empty resource_limits must create no configuration."
  }
}

run "unknown_key_fails_validation" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    resource_limits = { not_a_limit = 1 }
  }

  expect_failures = [var.resource_limits]
}

run "max_message_size_above_aws_maximum_fails_validation" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    resource_limits = { max_message_size = 134217729 }
  }

  expect_failures = [var.resource_limits]
}

# A different engine_version gives a different configuration name, which is what
# lets create_before_destroy keep both during a 4.2 -> 4.3 bump.
run "engine_version_is_part_of_configuration_name" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.2"
    host_instance_type = "mq.m7g.medium"
  }

  assert {
    condition     = aws_mq_configuration.main[0].name == "midaz-dev-rabbitmq-single-4.2"
    error_message = "The configuration name must carry the engine version."
  }
}

# Shared mode creates nothing: no configuration, no configuration_id.
run "shared_mode_creates_no_configuration" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    mode               = "shared"
    engine_version     = "4.3"
    host_instance_type = "mq.m7g.medium"
  }

  assert {
    condition     = length(aws_mq_configuration.main) == 0 && output.configuration_id == null
    error_message = "Shared mode must create no configuration and leave configuration_id null."
  }

  # The shared broker's amqps:// entry is picked although the https one is first.
  assert {
    condition     = output.endpoint == "b-shared1234.mq.us-east-1.on.aws" && output.port == 5671
    error_message = "Shared mode endpoint/port must come from the amqps:// entry, not the https Prometheus endpoint."
  }
}

# A map without max_message_size must plan on every Terraform version (an index
# on the missing key failed before 1.12).
run "partial_map_without_max_message_size_plans" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    engine_version     = "4.3"
    host_instance_type = "mq.m7g.medium"
    resource_limits    = { vhost_max = 5 }
  }

  assert {
    condition     = aws_mq_configuration.main[0].data == "vhost_max = 5\n"
    error_message = "A map without max_message_size must render as given."
  }
}

run "fractional_value_fails_validation" {
  command = plan

  module {
    source = "../../../_modules/rabbitmq-amazonmq"
  }

  variables {
    resource_limits = { connection_max = 1.5 }
  }

  expect_failures = [var.resource_limits]
}

# The root's default and the module's agree, and the root accepts a pass-through.
run "root_default_plans" {
  command = plan

  variables {
    allow_private_subnet_cidr_ingress      = false
    eks_node_security_group_lookup_enabled = false
    allowed_cidr_blocks                    = ["10.0.0.0/16"]
  }

  assert {
    condition     = length(var.resource_limits) == 1 && var.resource_limits["max_message_size"] == 134217728
    error_message = "The root default must keep the 3.13 message size."
  }
}

# The two runs below set the ROOT variable and read the module's output, so they
# fail if main.tf stops passing resource_limits to the module: the module default
# equals the root default, which is why an unset variable proves nothing. The
# module exposes only configuration_id, so a root run can tell whether a
# configuration exists, not what it holds: {} proves the variable is forwarded,
# and the non-default run proves a custom map still yields one. The rendered
# content is asserted on the module itself (v4_3_default_limits_create_configuration
# and several_limits_render_sorted).
run "root_passes_empty_limits_to_module" {
  command = apply

  variables {
    allow_private_subnet_cidr_ingress      = false
    eks_node_security_group_lookup_enabled = false
    allowed_cidr_blocks                    = ["10.0.0.0/16"]
    resource_limits                        = {}
  }

  assert {
    condition     = module.rabbitmq.configuration_id == null
    error_message = "resource_limits = {} on the root must reach the module and create no configuration."
  }
}

run "root_passes_non_default_limits_to_module" {
  command = apply

  variables {
    allow_private_subnet_cidr_ingress      = false
    eks_node_security_group_lookup_enabled = false
    allowed_cidr_blocks                    = ["10.0.0.0/16"]
    resource_limits = {
      connection_max   = 2000
      max_message_size = 134217728
    }
  }

  assert {
    condition     = module.rabbitmq.configuration_id != null
    error_message = "A non-empty resource_limits on the root must reach the module and create a configuration."
  }
}
