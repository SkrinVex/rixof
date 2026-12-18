// @mission
// @order: 3
// @title: King of the hill
// @title_ru: Покоритель вершины
// @desc: Find the way to the highest point around you. Any route counts — on the road or straight up the slope.
// @desc_ru: Доберитесь до самой высокой точки поблизости. Подойдёт любой путь — по дороге или напрямик по склону.

int target = -1;
vector3 top;
float startDist = 0;

void onStart()
{
    vector3 p = playerPos();
    top = findHighPoint(p, 700.0);
    if (top.y - p.y < 8.0) {
        // Flat map near here: a far point will do.
        top = findHighPoint(p, 1400.0);
    }
    startDist = (top - p).length();
    if (startDist < 60.0) {
        finish(false, 0, t("You are already on the top here. Drive down into a valley and try again.",
                           "Вы уже на вершине. Спуститесь пониже и попробуйте снова."));
        return;
    }
    target = addCheckpoint(top, 10.0);
    setNextCheckpoint(target);
    float k = isWinter() ? 0.7 : 1.0;
    setMedals(startDist / (40.0 * k / 3.6), startDist / (28.0 * k / 3.6), startDist / (18.0 * k / 3.6), true);
    setObjective(t("Reach the summit", "Доберитесь до вершины") + "  (+" + int(top.y - p.y) + t(" m up)", " м вверх)"));
    startTimer();
}

void onUpdate(float dt)
{
    setStatus(t("Height: ", "Высота: ") + int(playerPos().y - top.y) + t(" m", " м"));
}

void onCheckpoint(int id)
{
    if (id != target)
        return;
    float tm = timer();
    finish(true, tm, t("Summit reached in ", "Вершина взята за ") + formatFloat(tm, "", 0, 1) + t(" s", " с"));
}
