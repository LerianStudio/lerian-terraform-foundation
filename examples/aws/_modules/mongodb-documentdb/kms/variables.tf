variable "description" {
  description = "Description of the CMK."
  type        = string
}

variable "deletion_window_in_days" {
  description = "Waiting period Terraform would give a deletion of the CMK."
  type        = number
}

variable "alias" {
  description = "Alias of the CMK, without the alias/ prefix."
  type        = string
}

variable "tags" {
  description = "Tags of the CMK."
  type        = map(string)
}
