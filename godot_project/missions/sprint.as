// @mission
// @order: 1
// @title: Checkpoint sprint
// @title_ru: Спринт по чекпоинтам
// @desc: Eight checkpoints on a route the game lays out from where you stand. Drive through them in order, fast.
// @desc_ru: Восемь чекпоинтов по маршруту от того места, где вы стоите. Проезжайте по порядку и как можно быстрее.

array<vector3> route;
array<int> ids;
int nextIdx = 0;
bool started = false;
float startDelay = 3.0;
float routeLen = 0.0;

void onStart()
{
    route = makeRoute(playerPos(), playerDir(), 8, isWinter() ? 110.0 : 140.0);
    if (route.length() < 3) {
        finish(false, 0, t("No room for a route here. Drive to an open area and try again.",
                           "Здесь негде проложить маршрут. Выезжайте на открытое место и попробуйте снова."));
        return;
    }
    vector3 prev = playerPos();
    for (uint i = 0; i < route.length(); i++) {
        ids.insertLast(addCheckpoint(route[i], 7.0));
        routeLen += (route[i] - prev).length();
        prev = route[i];
    }
    setNextCheckpoint(ids[0]);
    // Medal times from the route length: average 70 / 55 / 42 km/h (slower on snow).
    float k = isWinter() ? 0.75 : 1.0;
    setMedals(routeLen / (70.0 * k / 3.6), routeLen / (55.0 * k / 3.6), routeLen / (42.0 * k / 3.6), true);
    setObjective(t("Get ready…", "Приготовьтесь…"));
    updateStatus();
}

void updateStatus()
{
    setStatus(t("Checkpoint ", "Чекпоинт ") + (nextIdx + 1) + "/" + ids.length());
}

void onUpdate(float dt)
{
    if (!started) {
        startDelay -= dt;
        message(startDelay > 0 ? "" + int(startDelay + 1.0) : t("GO!", "СТАРТ!"), 0.9);
        if (startDelay <= 0) {
            started = true;
            startTimer();
            setObjective(t("Drive through the checkpoints", "Проезжайте через чекпоинты"));
        }
    }
}

void onCheckpoint(int id)
{
    if (!started || id != ids[nextIdx])
        return;
    removeCheckpoint(id);
    nextIdx++;
    if (nextIdx >= int(ids.length())) {
        float tm = timer();
        finish(true, tm, t("Time: ", "Время: ") + formatFloat(tm, "", 0, 1) + t(" s", " с")
            + "\n" + t("Route: ", "Маршрут: ") + int(routeLen) + t(" m", " м"));
        return;
    }
    setNextCheckpoint(ids[nextIdx]);
    updateStatus();
    message(t("Checkpoint!", "Чекпоинт!") + "  " + formatFloat(timer(), "", 0, 1), 1.2);
}
