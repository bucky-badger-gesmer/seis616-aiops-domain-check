variable "web_instance_type" {
  description = "Instance type for the web servers."
  type        = string
  default     = "t3.micro"
}

variable "web_min_size" {
  description = "Fewest web servers; also the starting count."
  type        = number
  default     = 2
}

variable "web_max_size" {
  description = "Most web servers Auto Scaling may run."
  type        = number
  default     = 4
}

variable "db_instance_type" {
  description = "Instance type for the MySQL server."
  type        = string
  default     = "t3.micro"
}

variable "app_repository" {
  description = "Public Git repository the web servers clone the app from."
  type        = string
  default     = "https://github.com/bucky-badger-gesmer/seis616-aiops-domain-check.git"
}

variable "app_ref" {
  description = "Branch, tag or commit of the app to deploy. Changing it rolls the web servers."
  type        = string
  default     = "main"
}

variable "aiops_model_id" {
  description = "Bedrock model (inference profile) the AIOps agent runs on."
  type        = string
  default     = "us.amazon.ergo-1.0"
}
