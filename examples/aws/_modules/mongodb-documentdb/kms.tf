# Customer managed CMK used to encrypt the DocumentDB cluster storage. Local
# module because the key needs a lifecycle block, under the same state addresses.
module "docdb_kms_key" {
  source = "./kms"

  count = local.create ? 1 : 0

  description             = "KMS key for DocumentDB ${module.naming.name}"
  deletion_window_in_days = var.kms_deletion_window_in_days

  # The alias already carries the environment through module.naming.name, so it
  # is unique per env inside a single AWS account. Do not append the environment
  # again - the legacy stack used "docdb/${var.name}-${var.environment}".
  alias = "docdb/${module.naming.name}"

  tags = merge(module.naming.tags, { Name = "docdb/${module.naming.name}" })
}
