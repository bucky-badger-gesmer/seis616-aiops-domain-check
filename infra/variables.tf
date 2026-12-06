variable "web_instance_type" {
  description = "Instance type for the web server."
  type        = string
  default     = "t3.micro"
}

variable "app_repository" {
  description = "Public Git repository the server clones the app from."
  type        = string
  default     = "https://github.com/bucky-badger-gesmer/seis616-aiops-domain-check.git"
}

variable "app_ref" {
  description = "Branch, tag or commit of the app to deploy. Changing it replaces the server."
  type        = string
  default     = "main"
}
