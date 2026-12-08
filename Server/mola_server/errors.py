class APIError(Exception):
    def __init__(
        self, status: int, code: str, *, retryable: bool = False, details: dict | None = None
    ) -> None:
        super().__init__(code)
        self.status = status
        self.code = code
        self.retryable = retryable
        self.details = details
