"""One owner for a replaceable operation and the result its callers consume."""


class Operation:
    def __init__(self, owner, operation_id):
        self.owner = owner
        self.operation_id = operation_id
        self.cancelled = False

    def cancel(self):
        # Cancellation is cooperative; complete() does not consult this flag.
        self.cancelled = True

    def complete(self, value):
        self.owner.accept(self.operation_id, value)


class OperationOwner:
    def __init__(self):
        self.current = None
        self.result = None

    def start(self, operation_id):
        operation = Operation(self, operation_id)
        self.current = operation
        return operation

    def reset(self):
        if self.current is not None:
            self.current.cancel()
        self.current = None
        self.result = None

    def accept(self, operation_id, value):
        self.result = {"operation_id": operation_id, "value": value}
