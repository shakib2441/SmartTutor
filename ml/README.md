# Synthetic tutor recommendation demo

The pipeline creates 100 clearly synthetic Chattogram tutors and synthetic
student preferences/interactions under `ml/data/`. It trains a small
TensorFlow suitability classifier, evaluates it on held-out student groups,
and exports a TFLite model plus its preprocessing metadata to
`mobile_app/assets/ml/`.

Run from the repository root in an isolated Python environment:

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r ml\requirements.txt
.\.venv\Scripts\python.exe ml\train_tutor_recommender.py
.\.venv\Scripts\python.exe -m unittest discover -s ml -p "test_*.py"
```

The generated records stay in the ML data directory and are never inserted
into PostgreSQL or used as runtime tutor profiles. Evaluation metrics measure
only this seeded synthetic task and do not establish real-world recommendation
accuracy.
