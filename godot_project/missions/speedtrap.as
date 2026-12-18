// @mission
// @order: 5
// @title: Speed traps
// @title_ru: Радары
// @desc: Three speed cameras along a route. Fly through each one as fast as you can — the sum of speeds is your score.
// @desc_ru: Три камеры скорости на маршруте. Пролетайте каждую как можно быстрее — сумма скоростей и есть результат.

array<int> ids;
int nextIdx = 0;
float total = 0;
float minSpeed = 60;

void onStart()
{
    array<vector3> route = makeRoute(playerPos(), playerDir(), 3, 260.0);
    if (route.length() < 3) {
        finish(false, 0, t("No room for a route here. Drive to an open area and try again.",
                           "Здесь негде проложить маршрут. Выезжайте на открытое место и попробуйте снова."));
        return;
    }
    for (uint i = 0; i < route.length(); i++)
        ids.insertLast(addCheckpoint(route[i], 9.0));
    setNextCheckpoint(ids[0]);
    if (isWinter())
        minSpeed = 45;
    float k = isWinter() ? 0.75 : 1.0;
    setMedals(420 * k, 330 * k, 3 * minSpeed, false);
    setObjective(t("Pass each camera at ", "Проходите каждую камеру быстрее ") + int(minSpeed) + t(" km/h or more", " км/ч"));
    setScore(0);
}

void onUpdate(float dt)
{
    setStatus(t("Camera ", "Камера ") + (nextIdx + 1) + "/3   " + int(speedKmh()) + t(" km/h", " км/ч"));
}

void onCheckpoint(int id)
{
    if (id != ids[nextIdx])
        return;
    float v = speedKmh();
    removeCheckpoint(id);
    if (v < minSpeed) {
        finish(false, total, t("Too slow at camera ", "Слишком медленно на камере ") + (nextIdx + 1) + ": " + int(v) + t(" km/h", " км/ч"));
        return;
    }
    total += v;
    setScore(total);
    message(int(v) + t(" km/h", " км/ч"), 1.4);
    nextIdx++;
    if (nextIdx >= 3) {
        finish(true, total, t("Sum of speeds: ", "Сумма скоростей: ") + int(total) + t(" km/h", " км/ч"));
        return;
    }
    setNextCheckpoint(ids[nextIdx]);
}
