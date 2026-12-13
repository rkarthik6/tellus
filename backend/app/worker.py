import os
from celery import Celery
app = Celery("pitchgo", broker=os.environ["REDIS_URL"])
app.conf.update(task_serializer="json", accept_content=["json"], task_ignore_result=True, broker_connection_retry_on_startup=True)
@app.task(name="pitchgo.ping")
def ping():
    return "pong"
