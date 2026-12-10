"""Mock weather lookup tool for offline demos and tests."""

from __future__ import annotations

from typing import Any, Literal

from pydantic import Field

from app.tools.registry import Tool, ToolArgs

_MOCK_WEATHER_DATA: dict[str, dict[str, Any]] = {
    "beijing": {"city": "Beijing", "temp_c": 6, "condition": "Clear and breezy", "humidity": 32},
    "shanghai": {"city": "Shanghai", "temp_c": 14, "condition": "Cloudy", "humidity": 65},
    "shenzhen": {"city": "Shenzhen", "temp_c": 22, "condition": "Partly cloudy", "humidity": 70},
    "hangzhou": {"city": "Hangzhou", "temp_c": 13, "condition": "Light rain", "humidity": 80},
    "tokyo": {"city": "Tokyo", "temp_c": 11, "condition": "Clear", "humidity": 48},
    "san francisco": {"city": "San Francisco", "temp_c": 15, "condition": "Foggy", "humidity": 76},
}


class GetWeatherArgs(ToolArgs):
    city: str = Field(
        ...,
        description="City name, e.g. Beijing, Shanghai, Tokyo.",
    )
    unit: Literal["celsius", "fahrenheit"] = Field(
        default="celsius",
        description="Temperature unit; defaults to celsius.",
    )


def get_weather(args: GetWeatherArgs) -> dict[str, Any]:
    """Return deterministic mock weather for a city."""
    normalized = args.city.strip().lower()
    if not normalized:
        raise ValueError("city must not be empty")

    record = _MOCK_WEATHER_DATA.get(normalized) or _MOCK_WEATHER_DATA.get(args.city.strip())
    if record is None:
        seed = sum(ord(ch) for ch in normalized)
        record = {
            "city": args.city.strip(),
            "temp_c": 10 + (seed % 18),
            "condition": "Cloudy",
            "humidity": 45 + (seed % 35),
        }

    temp_c = record["temp_c"]
    if args.unit == "fahrenheit":
        temperature = round(temp_c * 9 / 5 + 32, 1)
        unit_label = "°F"
    else:
        temperature = temp_c
        unit_label = "°C"

    return {
        "city": record["city"],
        "temperature": temperature,
        "unit": unit_label,
        "condition": record["condition"],
        "humidity": f"{record['humidity']}%",
        "source": "mock_weather_service",
    }


WEATHER_TOOL = Tool(
    name="get_weather",
    description="Look up current weather for a city (mock demo tool for tool calling).",
    args_model=GetWeatherArgs,
    handler=get_weather,
)
