// @mission
// @order: 4
// @title: Fragile cargo
// @title_ru: Хрупкий груз
// @desc: Five checkpoints, no time limit — but every bump costs. Damage the car too much and the cargo is lost.
// @desc_ru: Пять чекпоинтов без лимита времени, но каждый удар на счету. Повредите машину сильнее — груз пропал.

array<int> ids;
int nextIdx = 0;
const int LIMIT = 120;

void onStart()
{
    array<vector3> route = makeRoute(playerPos(), playerDir(), 5, 160.0);
    if (route.length() < 3) {
        finish(false, 0, t("No room for a route here. Drive to an open area and try again.",
                           "Здесь негде проложить маршрут. Выезжайте на открытое место и попробуйте снова."));
        return;
    }
    for (uint i = 0; i < route.length(); i++)
        ids.insertLast(addCheckpoint(route[i], 8.0));
    setNextCheckpoint(ids[0]);
    // Medals by damage left: lower is better.
    setMedals(5, 30, LIMIT, true);
    setObjective(t("Deliver the cargo without damage", "Довезите груз без повреждений"));
    startTimer();
}

void onUpdate(float dt)
{
    int d = damage();
    int left = max(0, 100 - d * 100 / LIMIT);
    setStatus(t("Cargo: ", "Груз: ") + left + "%   " + (nextIdx + 1) + "/" + ids.length());
    if (d > LIMIT)
        finish(false, d, t("The cargo broke. Drive softer over bumps and kerbs.", "Груз разбит. Мягче на кочках и бордюрах."));
}

void onCheckpoint(int id)
{
    if (id != ids[nextIdx])
        return;
    removeCheckpoint(id);
    nextIdx++;
    if (nextIdx >= int(ids.length())) {
        int d = damage();
        finish(true, d, t("Delivered! Cargo intact: ", "Доставлено! Груз цел на ") + max(0, 100 - d * 100 / LIMIT) + "%"
            + "\n" + t("Time: ", "Время: ") + formatFloat(timer(), "", 0, 1) + t(" s", " с"));
        return;
    }
    setNextCheckpoint(ids[nextIdx]);
    message(t("Checkpoint", "Чекпоинт") + " " + nextIdx + "/" + ids.length(), 1.0);
}
