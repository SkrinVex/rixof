// @mission
// @order: 2
// @title: Drift challenge
// @title_ru: Дрифт-зачёт
// @desc: 60 seconds to score drift points. Bigger angle and more speed score more; keep a drift going for a combo.
// @desc_ru: 60 секунд, чтобы набрать очки за занос. Больше угол и скорость — больше очков; длинный занос даёт множитель.

float score = 0.0;
float combo = 1.0;
float chain = 0.0;       // points of the current drift, banked when it ends cleanly
float driftTime = 0.0;
float calm = 0.0;
bool started = false;
float startDelay = 3.0;
int dmgAtChain = 0;
const float LIMIT = 60.0;

void onStart()
{
    setMedals(6000, 3500, 1500, false);
    setObjective(t("Get ready…", "Приготовьтесь…"));
    setScore(0);
}

void onUpdate(float dt)
{
    if (!started) {
        startDelay -= dt;
        message(startDelay > 0 ? "" + int(startDelay + 1.0) : t("GO!", "СТАРТ!"), 0.9);
        if (startDelay <= 0) {
            started = true;
            startTimer();
            showCountdown(LIMIT);
            setObjective(t("Drift! Angle over 15° at 25+ km/h", "Дрифтуйте! Угол больше 15° на скорости от 25 км/ч"));
        }
        return;
    }
    float ang = driftAngle();
    float spd = speedKmh();
    if (ang > 15.0 && spd > 25.0) {
        if (chain == 0)
            dmgAtChain = damage();
        driftTime += dt;
        calm = 0;
        combo = 1.0 + min(driftTime / 2.0, 4.0);
        chain += ang * spd * dt / 12.0;
    } else {
        calm += dt;
        if (calm > 0.6 && chain > 0) {
            // A crash during the drift loses its points.
            if (damage() - dmgAtChain > 25) {
                message(t("Crashed — drift lost", "Удар — занос не засчитан"), 1.5);
            } else {
                score += chain * combo;
                message("+" + int(chain * combo) + "  x" + formatFloat(combo, "", 0, 1), 1.2);
            }
            chain = 0;
            driftTime = 0;
            combo = 1.0;
            dmgAtChain = damage();
        }
    }
    setScore(score + chain * combo);
    setStatus(chain > 0 ? "x" + formatFloat(combo, "", 0, 1) + "  " + int(ang) + "°" : "");
    if (timer() >= LIMIT) {
        if (chain > 0 && damage() - dmgAtChain <= 25)
            score += chain * combo;
        finish(score >= 1500, score, t("Points: ", "Очки: ") + int(score)
            + (score >= 1500 ? "" : "\n" + t("Need 1500 for bronze", "Для бронзы нужно 1500")));
    }
}
