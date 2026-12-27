
const int STEERING_PIN = A0;

const int SMOOTHNESS = 10; // 0 = none, 100 = maximum

const int DEADBAND = 5;

float filteredSteering = 0;

void setup() {
  Serial.begin(9600);
  filteredSteering = analogRead(STEERING_PIN);
}

void loop() {
  int raw = analogRead(STEERING_PIN);

  int level = constrain(SMOOTHNESS, 0, 100);

  // Exponential smoothing factor:
  // 0   = 1.00 (no smoothing)
  // 50  = 0.12 (balanced)
  // 100 = 0.01 (extreme smoothing)
  float alpha = 1.0f - (level / 100.0f);
  alpha = alpha * alpha * alpha;
  alpha = 0.01f + alpha * 0.99f;

  if (level == 0) {
    filteredSteering = raw;
  } else {
    float difference = raw - filteredSteering;

    if (abs(difference) > DEADBAND) {
      filteredSteering += alpha * difference;
    }
  }

  Serial.println((int)(filteredSteering + 0.5f));

  delay(2);
}
