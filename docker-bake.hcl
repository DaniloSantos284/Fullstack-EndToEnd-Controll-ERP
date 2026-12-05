variable "API_IMAGE" {
  default = "stock-api:local"
}

variable "GATEWAY_TESTS_IMAGE" {
  default = "stock-gateway-tests:local"
}

group "default" {
  targets = ["api", "gateway-tests"]
}

target "backend" {
  context = "./backend"
}

target "api" {
  inherits = ["backend"]
  target   = "runtime"
  tags     = ["${API_IMAGE}"]
}

target "gateway-tests" {
  inherits = ["backend"]
  target   = "build"
  tags     = ["${GATEWAY_TESTS_IMAGE}"]
}
