variable "environment" {
  description = "Target deployment environment (dev, uat, or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "uat", "prod"], var.environment)
    error_message = "environment must be one of: dev, uat, prod."
  }
}

variable "project_id" {
  description = "Environment GCP project ID provisioned by infra/stacks/platform (includes random -xxxx suffix)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id)) && length(split("-", var.project_id)) >= 2
    error_message = "project_id must be a valid GCP project ID (6-30 lowercase alphanumeric/hyphen chars with trailing -<suffix>)."
  }
}

variable "region" {
  description = "GCP region matching the platform project and BigLake catalog."
  type        = string
  default     = "us-central1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region identifier (e.g., us-central1)."
  }
}

variable "domains" {
  description = "Map of domain name => parsed domain.yaml manifest (Spec 05 §4.1). Empty map {} is allowed for unpromoted environments."
  type = map(object({
    schema_version    = number
    domain            = string
    business_function = string
    owner_group       = string
    description       = string
    cost_center       = optional(string)
    storage = optional(object({
      raw_retention_days = optional(number)
    }), {})
    ingestion = optional(object({
      enable_streaming = optional(bool, false)
    }), {})
  }))
  default  = {}
  nullable = false

  validation {
    condition = alltrue([
      for k, v in var.domains : v.schema_version == 1
    ])
    error_message = "Every domain manifest must declare schema_version == 1."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      k == v.domain && can(regex("^[a-z][a-z0-9_]{1,30}[a-z0-9]$", v.domain))
    ])
    error_message = "Every domain map key must equal manifest.domain and match ^[a-z][a-z0-9_]{1,30}[a-z0-9]$."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      length(v.business_function) >= 3 && length(v.business_function) <= 120
    ])
    error_message = "Every domain business_function must be 3-120 characters."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", v.owner_group))
    ])
    error_message = "Every domain owner_group must be a valid group email address."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      length(v.description) >= 10 && length(v.description) <= 500
    ])
    error_message = "Every domain description must be 10-500 characters."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      v.cost_center == null ? true : can(regex("^[a-z][a-z0-9-]{1,61}[a-z0-9]$", v.cost_center))
    ])
    error_message = "Optional domain cost_center must match ^[a-z][a-z0-9-]{1,61}[a-z0-9]$."
  }

  validation {
    condition = alltrue([
      for k, v in var.domains :
      try(v.storage.raw_retention_days, null) == null ? true : (
        floor(v.storage.raw_retention_days) == v.storage.raw_retention_days &&
        v.storage.raw_retention_days >= 7 &&
        v.storage.raw_retention_days <= 3650
      )
    ])
    error_message = "Optional storage.raw_retention_days must be an integer between 7 and 3650."
  }
}

variable "biglake_service_account" {
  description = "Google-managed BigLake catalog service account email (Spec 04 platform output)."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.gserviceaccount\\.com$", var.biglake_service_account))
    error_message = "biglake_service_account must be a valid GCP service account email (*.gserviceaccount.com)."
  }
}

variable "bigquery_connection_sa" {
  description = "Google-managed BigQuery connection service account email (Spec 04 platform output)."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.gserviceaccount\\.com$", var.bigquery_connection_sa))
    error_message = "bigquery_connection_sa must be a valid GCP service account email (*.gserviceaccount.com)."
  }
}

variable "default_raw_retention_days" {
  description = "Default raw/ and quarantine/ retention in days when omitted in domain.yaml (dev 30, uat 90, prod 365)."
  type        = number
  default     = 30

  validation {
    condition     = floor(var.default_raw_retention_days) == var.default_raw_retention_days && var.default_raw_retention_days >= 7 && var.default_raw_retention_days <= 3650
    error_message = "default_raw_retention_days must be an integer between 7 and 3650."
  }
}

variable "soft_delete_retention_seconds" {
  description = "GCS bucket soft-delete retention window in seconds (7-90 days; default 7 days)."
  type        = number
  default     = 604800

  validation {
    condition     = floor(var.soft_delete_retention_seconds) == var.soft_delete_retention_seconds && var.soft_delete_retention_seconds >= 604800 && var.soft_delete_retention_seconds <= 7776000
    error_message = "soft_delete_retention_seconds must be an integer between 604800 (7 days) and 7776000 (90 days)."
  }
}

variable "platform_name" {
  description = "Platform identifier label value (Spec 01 mandatory labels)."
  type        = string
  default     = "unified-data-platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,61}[a-z0-9]$", var.platform_name))
    error_message = "platform_name must be a valid lowercase GCP label value."
  }
}

variable "cost_center" {
  description = "Default cost center label value when omitted in domain.yaml."
  type        = string
  default     = "engineering-playground"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,61}[a-z0-9]$", var.cost_center))
    error_message = "cost_center must be a valid lowercase GCP label value."
  }
}
